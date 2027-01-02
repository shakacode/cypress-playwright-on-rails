require 'socket'
require 'timeout'
require 'fileutils'
require 'net/http'
require 'thread'
require 'cypress_on_rails/configuration'

module CypressOnRails
  class ServerError < StandardError
  end

  class Server
    MAX_STARTUP_OUTPUT_BYTES = 4_096
    MAX_STARTUP_OUTPUT_LINES = 50
    SERVER_OUTPUT_DRAIN_TIMEOUT = 0.5
    SERVER_OUTPUT_THREAD_JOIN_TIMEOUT = 0.05
    SERVER_OUTPUT_FORWARD_QUEUE_SIZE = 16
    SERVER_OUTPUT_FORWARD_BACKPRESSURE_TIMEOUT = 0.1
    # Fallback used when the configuration does not supply a usable
    # server_shutdown_timeout; see Configuration#server_shutdown_timeout.
    SERVER_STOP_TIMEOUT = 10
    # A process cannot ignore KILL, so a short fixed grace is enough to reap it.
    # Keeping it fixed bounds a whole stop at server_shutdown_timeout plus this,
    # rather than at twice a configurable timeout.
    SERVER_KILL_GRACE_TIMEOUT = 5
    SERVER_STOP_POLL_INTERVAL = 0.05
    # Bounded attempts shared by free-port selection and the respawn that
    # follows a lost bind race; see #find_available_port and
    # #wait_for_server_with_bind_retry.
    PORT_ACQUISITION_ATTEMPTS = 3
    PORT_PROBE_HOST = '127.0.0.1'.freeze
    # Rails reports a lost bind race through the adapter, so match both the
    # errno name and the message Puma/Ruby print for it. The errno text alone
    # is ambiguous, so #lost_port_bind_race? also requires the failing line to
    # name this listener's port; see #server_port_reference_pattern.
    PORT_BIND_FAILURE_PATTERN = /Address already in use|EADDRINUSE/i.freeze

    Info = Struct.new(:host, :port, :pid, :pgid, :base_url, keyword_init: true)

    attr_reader :host, :port, :framework, :install_folder

    def initialize(options = {})
      config = CypressOnRails.configuration

      @framework = options[:framework] || :cypress
      @host = options[:host] || config.server_host
      configured_port = options[:port] || config.server_port
      # Only an auto-selected port may be re-selected after a lost bind race;
      # an explicitly configured port is the user's choice and is left alone.
      @port_auto_selected = configured_port.nil?
      @port = configured_port || find_available_port
      @port = @port.to_i if @port
      @install_folder = options[:install_folder] || config.install_folder || detect_install_folder
      @transactional = options.fetch(:transactional, config.transactional_server)
      # Process management: track PID and process group for proper cleanup
      @server_pid = @server_pgid = nil
      @server_running = false
    end

    # Runs the block with the managed Rails server up, passing it a frozen Info,
    # and returns the block's value. The server is stopped when the block returns, raises or exits.
    def with_server
      raise ArgumentError, 'with_server requires a block' unless block_given?
      raise ServerError, 'server is already running on this CypressOnRails::Server instance' if @server_running

      start_server { yield Info.new(host: host, port: port, pid: @server_pid, pgid: @server_pgid, base_url: base_url).freeze }
    end

    def open
      with_server { run_command(open_command, "Opening #{framework} test runner") }
    end

    def run
      with_server do
        result = run_command(run_command_args, "Running #{framework} tests")
        exit(result ? 0 : 1)
      end
    end

    def init
      ensure_install_folder_exists
      puts "#{framework.to_s.capitalize} configuration initialized at #{install_folder}"
    end

    private

    def detect_install_folder
      # Check common locations for cypress/playwright installation
      possible_folders = ['e2e', 'spec/e2e', 'spec/cypress', 'spec/playwright', 'cypress', 'playwright']
      folder = possible_folders.find { |f| File.exist?(File.expand_path(f)) }
      folder || 'e2e'
    end

    def ensure_install_folder_exists
      unless File.exist?(install_folder)
        puts "Creating #{install_folder} directory..."
        FileUtils.mkdir_p(install_folder)
      end
    end

    # Picks an ephemeral port and confirms it can still be bound. Another
    # process can claim the port between the probe and the confirmation, so the
    # acquisition is retried a bounded number of times before giving up.
    def find_available_port
      attempts = 0
      begin
        attempts += 1
        acquire_available_port
      rescue Errno::EADDRINUSE => error
        retry if attempts < PORT_ACQUISITION_ATTEMPTS

        raise ServerError, "Unable to acquire a free port on #{PORT_PROBE_HOST} after " \
                           "#{attempts} attempts: #{error.class}: #{error.message}. " \
                           'Set config.server_port (or CYPRESS_RAILS_PORT) to a known free port.'
      end
    end

    def acquire_available_port
      port = detect_free_port
      confirm_port_available(port)
      port
    end

    def detect_free_port
      socket = TCPServer.new(PORT_PROBE_HOST, 0)
      socket.addr[1]
    ensure
      socket&.close
    end

    # Re-binding the detected port is where a lost bind race surfaces as
    # Errno::EADDRINUSE instead of a confusing Rails server boot failure.
    def confirm_port_available(port)
      socket = TCPServer.new(PORT_PROBE_HOST, port)
      socket.close
    end

    def start_server
      @server_running = true
      config = CypressOnRails.configuration
      run_hook(config.before_server_start)

      ENV['CYPRESS'] = '1'
      env_set = true
      ENV['RAILS_ENV'] ||= 'test'

      spawned = spawn_server

      timeout_result = stop_result = result = transaction_started = nil
      begin
        timeout_result = wait_for_server_with_bind_retry
        unless timeout_result
          run_hook(config.after_server_start)

          puts "Rails server started on #{base_url}"

          if @transactional && defined?(ActiveRecord::Base)
            ActiveRecord::Base.connection.begin_transaction(joinable: false)
            transaction_started = true
            run_hook(config.after_transaction_start)
          end

          result = yield
        end
      ensure
        begin
          finish_run(config, transaction_started)
        ensure
          # @server_pid rather than the first pid: a bind-race retry respawns.
          stop_result = stop_server(@server_pid)
        end
      end

      raise server_start_timeout_failure(timeout_result[:timeout], timeout_result[:status], stop_result) if timeout_result

      result
    ensure
      ENV.delete('CYPRESS') if env_set
      # Stays set when stopping failed, because the server may still be running.
      @server_running = false if stop_result || !spawned
    end

    # Skips the rollback when this run never opened a transaction, because the
    # open one is then the caller's.
    def finish_run(config, transaction_started)
      run_hook(config.before_server_stop)
    ensure
      ActiveRecord::Base.connection.rollback_transaction if transaction_started && ActiveRecord::Base.connection.transaction_open?
    end

    def spawn_server
      rails_args = File.exist?('bin/rails') ? ['bin/rails'] : ['bundle', 'exec', 'rails']
      server_args = rails_args + ['server', '-p', port.to_s, '-b', host]

      puts "Starting Rails server: #{server_args.join(' ')}"

      @server_command = server_args
      # Cleared so that a failed spawn never signals the previous group.
      @server_pid = @server_pgid = @server_exit_status = nil
      @server_status_unavailable = @server_stopped = false
      start_server_output_capture
      begin
        @server_pid = spawn(*server_args, out: @server_stdout_writer, err: @server_stderr_writer, pgroup: true)
        @server_pgid = @server_pid
      rescue SystemCallError, ArgumentError => error
        close_server_output_writers
        drain_server_output
        raise ServerError, "Rails server command #{@server_command.join(' ')} failed to spawn; " \
                           "process status unavailable: #{error.class}: #{error.message}"
      ensure
        close_server_output_writers
      end
      @server_pid
    end

    # Confirming a free port cannot close the race entirely: the probe socket
    # has to be released before Rails can bind it, and another process can take
    # it in that window. When the port was auto-selected and the server exits
    # reporting a bind failure, pick a fresh port and respawn, sharing the
    # PORT_ACQUISITION_ATTEMPTS budget with #find_available_port.
    def wait_for_server_with_bind_retry
      attempts = 1
      begin
        wait_for_server
      rescue ServerError => error
        raise unless lost_port_bind_race?
        raise port_bind_retries_exhausted(attempts, error) if attempts >= PORT_ACQUISITION_ATTEMPTS

        attempts += 1
        CypressOnRails.configuration.logger.warn(
          "Rails server could not bind port #{port}, retrying on a new port " \
          "(attempt #{attempts} of #{PORT_ACQUISITION_ATTEMPTS})"
        )
        # Reaping the leader does not remove anything it spawned before losing
        # the port, and the respawn below overwrites @server_pgid, which would
        # strand that group beyond the final #stop_server: an orphan can hold a
        # port or a database connection into later runs. Reuse the normal
        # TERM-then-KILL escalation; a group that is already gone is a no-op
        # there, since the signal helpers treat ESRCH on a reaped server as
        # success.
        stop_server(@server_pid)
        @port = find_available_port
        spawn_server
        retry
      end
    end

    def lost_port_bind_race?
      return false unless @port_auto_selected

      port_reference = server_port_reference_pattern
      recent_server_output.each_line.any? do |line|
        PORT_BIND_FAILURE_PATTERN.match?(line) && port_reference.match?(line)
      end
    end

    # An initializer or dependency that cannot bind an unrelated port (a
    # database, a metrics endpoint, an embedded service) prints the same errno
    # text as a lost Rails bind race. Respawning on a fresh port would retry a
    # deterministic boot failure and then blame a port that was never the
    # problem, so only a failure naming this listener counts. Adapters spell
    # that as `port 4321` (Ruby's bind(2) message) or as `127.0.0.1:4321` in a
    # host/URI form; a failure that names neither is reported as-is.
    def server_port_reference_pattern
      /(?:\bport\s+|:)#{Regexp.escape(port.to_s)}\b/
    end

    def port_bind_retries_exhausted(attempts, error)
      ServerError.new("Rails server could not bind an auto-selected port after #{attempts} attempts. " \
                      'Set config.server_port (or CYPRESS_RAILS_PORT) to a known free port.' \
                      "\n#{error.message}")
    end

    def wait_for_server(timeout = 30)
      Timeout.timeout(timeout, Timeout::Error) do
        loop do
          ready = server_responding?
          # Check the spawned server after probing, and before accepting the
          # probe: a readiness response only proves that some process owns the
          # port, so a competing server that won the final bind race must not
          # be mistaken for ours.
          raise server_start_failure unless server_still_running?
          break if ready

          sleep 0.1
        end
      end
      nil
    rescue Timeout::Error
      raise server_start_failure if server_exited?

      {
        timeout: timeout,
        status: process_exists?(@server_pid) ? 'process status running' : 'process status unavailable'
      }
    end

    # The spawned leader may hand its listener to another member of its process
    # group and exit (see #stop_server), so a reaped leader alone does not mean
    # the server is gone. Once the whole group is gone, nothing we spawned can
    # be answering, and a readiness response belongs to a competing process.
    def server_still_running?
      return true unless server_exited?

      process_group_exists?
    end

    def server_responding?
      config = CypressOnRails.configuration
      readiness_path = config.server_readiness_path || '/'
      timeout = config.server_readiness_timeout || 5
      uri = URI("http://#{host}:#{port}#{readiness_path}")

      response = Net::HTTP.start(uri.host, uri.port, open_timeout: timeout, read_timeout: timeout) do |http|
        http.get(uri.path)
      end

      # Accept 200-399 (success and redirects), reject 404 and 5xx
      # 3xx redirects are considered "ready" because the server is responding correctly
      (200..399).cover?(response.code.to_i)
    rescue Errno::ECONNREFUSED, Errno::EADDRNOTAVAIL, Errno::ETIMEDOUT, SocketError,
           Net::OpenTimeout, Net::ReadTimeout, Net::HTTPBadResponse
      false
    end

    def stop_server(pid)
      return :terminal unless pid
      begin
        leader_terminal = server_terminal? || server_exited?
        return :terminal if leader_terminal && !@server_pgid

        announce_stop(pid)
        shutdown_timeout = server_shutdown_timeout
        send_term_signal(pid)
        if @server_pgid
          unless wait_for_server_group_exit(monotonic_time + shutdown_timeout)
            # Logged last, so that a raising logger can't prevent the KILL.
            send_kill_signal(pid)
            wait_for_server_group_exit(monotonic_time + SERVER_KILL_GRACE_TIMEOUT)
            CypressOnRails.configuration.logger.warn("Server process group did not terminate after TERM signal, sent KILL")
          end
          return leader_terminal ? :terminal_group_signaled : :signaled
        end

        unless wait_for_server_exit(monotonic_time + shutdown_timeout)
          unless server_exited?
            send_kill_signal(pid)
            wait_for_server_exit(monotonic_time + SERVER_KILL_GRACE_TIMEOUT)
          end
          CypressOnRails.configuration.logger.warn("Server did not terminate after TERM signal, sent KILL")
        end
        :signaled
      ensure
        wait_for_server_output
      end
    end

    # A closed output pipe must not keep the server from being signaled.
    def announce_stop(pid)
      puts "Stopping Rails server (PID: #{pid})"
    rescue SystemCallError, IOError
      # Nobody is reading the output any more.
    end

    # Seconds to wait after TERM before escalating to KILL. Falls back to the
    # built-in default when a caller supplies a configuration double without it.
    def server_shutdown_timeout
      timeout = CypressOnRails.configuration.server_shutdown_timeout
      timeout.is_a?(Numeric) && timeout > 0 ? timeout : SERVER_STOP_TIMEOUT
    end

    def wait_for_server_exit(deadline)
      loop do
        return true if server_exited?
        now = monotonic_time
        return false if now >= deadline

        sleep [SERVER_STOP_POLL_INTERVAL, deadline - now].min
      end
    end

    def wait_for_server_group_exit(deadline)
      loop do
        server_exited? unless server_terminal?
        return true unless process_group_exists?
        now = monotonic_time
        return false if now >= deadline

        sleep [SERVER_STOP_POLL_INTERVAL, deadline - now].min
      end
    end

    def start_server_output_capture
      # Identifies this capture generation. A bind-race respawn starts a new
      # one while the previous attempt's readers may still be winding down
      # (#drain_server_output kills them, which is asynchronous), and their
      # bytes belong to the attempt they were started for.
      @server_output_token = Object.new
      @server_output = +''
      @server_output_mutex = Mutex.new
      @server_output_streams = []
      @server_output_readers = []
      @server_output_forwarders = []

      begin
        stdout_reader, @server_stdout_writer = IO.pipe
        @server_output_streams << [stdout_reader, SizedQueue.new(SERVER_OUTPUT_FORWARD_QUEUE_SIZE), $stdout]
        stderr_reader, @server_stderr_writer = IO.pipe
        @server_output_streams << [stderr_reader, SizedQueue.new(SERVER_OUTPUT_FORWARD_QUEUE_SIZE), $stderr]

        token = @server_output_token
        @server_output_streams.each do |reader, queue, _stream|
          @server_output_readers << start_server_output_reader(reader, queue, token)
        end
        @server_output_streams.each do |_reader, queue, stream|
          @server_output_forwarders << start_server_output_forwarder(queue, stream)
        end
      rescue StandardError
        close_server_output_writers
        Array(@server_output_streams).each { |reader, _queue, _stream| reader.close unless reader.closed? }
        stop_server_output_readers
        stop_server_output_forwarders
        raise
      end
    end

    def start_server_output_reader(reader, queue, token = @server_output_token)
      Thread.new do
        forwarding = true
        forwarding_deadline = nil
        loop do
          output = reader.readpartial(1_024)
          capture_server_output(output, token)
          if forwarding
            forwarding, forwarding_deadline = enqueue_server_output(queue, output, forwarding_deadline)
          end
        end
      rescue EOFError, IOError
        # The server closed its output stream.
      ensure
        enqueue_server_output_end(queue, forwarding_deadline) if forwarding
        reader.close unless reader.closed?
      end
    end

    def start_server_output_forwarder(queue, stream)
      Thread.new do
        forwarding = true
        loop do
          output = queue.pop
          break unless output

          next unless forwarding

          begin
            stream.write(output)
            stream.flush
          rescue SystemCallError, IOError, EncodingError
            forwarding = false
          end
        end
      end
    end

    def capture_server_output(output, token = @server_output_token)
      @server_output_mutex.synchronize do
        # Ignore a reader that outlived its spawn attempt: its bytes would
        # otherwise be attributed to the current attempt, both in the startup
        # diagnostics and in #lost_port_bind_race?.
        return unless token.equal?(@server_output_token)

        @server_output << output
        if @server_output.bytesize > MAX_STARTUP_OUTPUT_BYTES
          @server_output = @server_output.byteslice(-MAX_STARTUP_OUTPUT_BYTES, MAX_STARTUP_OUTPUT_BYTES)
        end
      end
    end

    def server_exited?
      return true if server_terminal?

      terminal = false
      Thread.handle_interrupt(Timeout::Error => :never) do
        begin
          result = Process.waitpid2(@server_pid, Process::WNOHANG)
          if result
            @server_exit_status = result.last
            @server_stopped = true
            terminal = true
          end
        rescue Errno::ECHILD
          @server_status_unavailable = true
          @server_stopped = true
          terminal = true
        end
      end
      terminal
    end

    def server_start_failure
      drain_server_output
      status = @server_exit_status
      message = "Rails server command #{@server_command.join(' ')} exited during startup with #{process_status(status)}"
      output = recent_server_output
      message += "\nRecent server output:\n#{output}" unless output.empty?
      ServerError.new(message)
    end

    def server_start_timeout_failure(timeout, timeout_status = nil, stop_result = nil)
      if timeout_status
        status = startup_process_status if terminal_stop_result?(stop_result)
        status ||= timeout_status
      else
        if server_exited?
          status = startup_process_status
          drain_server_output
        else
          status = process_exists?(@server_pid) ? 'process status running' : 'process status unavailable'
          stop_result = stop_server(@server_pid)
          status = startup_process_status if stop_result == :terminal
        end
      end
      message = "Rails server command #{@server_command.join(' ')} failed to become ready after #{timeout} seconds with #{status}"
      output = recent_server_output
      message += "\nRecent server output:\n#{output}" unless output.empty?
      ServerError.new(message)
    end

    def process_status(status)
      return 'process status unavailable' if @server_status_unavailable
      return 'an unknown process status' unless status
      return "exit status #{status.exitstatus}" if status.exited?

      "signal #{status.termsig}"
    end

    def startup_process_status
      return 'process status unavailable' if @server_status_unavailable

      process_status(@server_exit_status)
    end

    def terminal_stop_result?(result)
      result == :terminal || result == :terminal_group_signaled
    end

    def server_terminal?
      @server_exit_status || @server_status_unavailable || @server_stopped
    end

    def recent_server_output
      @server_output_mutex.synchronize do
        output = @server_output.each_line.to_a.last(MAX_STARTUP_OUTPUT_LINES).join
        output = output.byteslice(-MAX_STARTUP_OUTPUT_BYTES, MAX_STARTUP_OUTPUT_BYTES) if output.bytesize > MAX_STARTUP_OUTPUT_BYTES
        output.force_encoding(Encoding::UTF_8).scrub('')
      end
    end

    def close_server_output_writers
      [@server_stdout_writer, @server_stderr_writer].compact.each do |writer|
        writer.close unless writer.closed?
      end
    end

    def wait_for_server_output
      drain_server_output
    end

    def drain_server_output
      deadline = monotonic_time + SERVER_OUTPUT_DRAIN_TIMEOUT
      close_server_output_writers
      wait_for_server_output_readers(deadline)
    ensure
      Array(@server_output_streams).each do |reader, _queue, _stream|
        reader.close unless reader.closed?
      end
      stop_server_output_readers
      stop_server_output_forwarders(deadline)
    end

    def wait_for_server_output_readers(deadline)
      Array(@server_output_readers).each do |reader|
        timeout = deadline - monotonic_time
        break if timeout <= 0

        reader.join(timeout)
      end
    end

    def enqueue_server_output_end(queue, deadline)
      enqueue_server_output(queue, nil, deadline)
    end

    def enqueue_server_output(queue, output, deadline)
      deadline = nil if deadline && queue.empty?
      loop do
        queue.push(output, true)
        return [true, deadline]
      rescue ThreadError
        deadline ||= monotonic_time + SERVER_OUTPUT_FORWARD_BACKPRESSURE_TIMEOUT
        return false if monotonic_time >= deadline

        sleep 0.001
      end
    end

    def stop_server_output_forwarders(deadline = nil)
      deadline ||= monotonic_time + SERVER_OUTPUT_THREAD_JOIN_TIMEOUT
      forwarders = Array(@server_output_forwarders)
      forwarders.each do |forwarder|
        timeout = deadline - monotonic_time
        forwarder.join(timeout) if timeout > 0
      end
      forwarders.each do |forwarder|
        forwarder.kill if forwarder.alive?
        forwarder.join(SERVER_OUTPUT_THREAD_JOIN_TIMEOUT)
      end
    end

    def stop_server_output_readers
      Array(@server_output_readers).each { |reader| reader.kill if reader.alive? }
      Array(@server_output_readers).each { |reader| reader.join(SERVER_OUTPUT_THREAD_JOIN_TIMEOUT) }
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def send_term_signal(pid)
      send_server_signal('TERM', pid)
    end

    def send_kill_signal(pid)
      send_server_signal('KILL', pid)
    end

    def send_server_signal(signal, pid)
      if @server_pgid
        Process.kill(signal, -@server_pgid)
      elsif process_exists?(pid)
        safe_kill_process(signal, pid)
      end
    rescue Errno::ESRCH, Errno::EPERM => e
      return if server_terminal?

      safe_kill_process(signal, pid) if process_exists?(pid)
      CypressOnRails.configuration.logger.warn("Failed to kill process group #{@server_pgid}: #{e.message}, tried single process")
    end

    def process_group_exists?
      return false unless @server_pgid

      Process.kill(0, -@server_pgid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end

    def process_exists?(pid)
      return false unless pid
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH, Errno::EPERM
      false
    end

    def safe_kill_process(signal, pid)
      Process.kill(signal, pid) if pid
    rescue Errno::ESRCH, Errno::EPERM
      # Process already terminated or permission denied
    end

    def base_url
      "http://#{host}:#{port}"
    end

    def open_command
      case framework
      when :cypress
        if command_exists?('yarn')
          ['yarn', 'cypress', 'open', '--project', install_folder, '--config', "baseUrl=#{base_url}"]
        elsif command_exists?('npx')
          ['npx', 'cypress', 'open', '--project', install_folder, '--config', "baseUrl=#{base_url}"]
        else
          ['cypress', 'open', '--project', install_folder, '--config', "baseUrl=#{base_url}"]
        end
      when :playwright
        run_command_args + ['--ui']
      end
    end

    def run_command_args
      case framework
      when :cypress
        if command_exists?('yarn')
          ['yarn', 'cypress', 'run', '--project', install_folder, '--config', "baseUrl=#{base_url}"]
        elsif command_exists?('npx')
          ['npx', 'cypress', 'run', '--project', install_folder, '--config', "baseUrl=#{base_url}"]
        else
          ['cypress', 'run', '--project', install_folder, '--config', "baseUrl=#{base_url}"]
        end
      when :playwright
        if command_exists?('yarn')
          ['yarn', 'playwright', 'test'] + playwright_config_args
        elsif command_exists?('npx')
          ['npx', 'playwright', 'test'] + playwright_config_args
        else
          ['playwright', 'test'] + playwright_config_args
        end
      end
    end

    def playwright_config_args
      config_names = %w[ts js mts mjs cts cjs].map { |extension| "playwright.config.#{extension}" }
      return [] if config_names.any? { |name| File.file?(name) }
      return [] unless config_names.any? { |name| File.file?(File.join(install_folder, name)) }

      ['--config', install_folder]
    end

    # Cypress receives the URL through --config; Playwright has no such URL flag,
    # so its config reads it from BASE_URL (see docs/PLAYWRIGHT_GUIDE.md).
    def run_command(command_args, description)
      puts "#{description}: #{command_args.join(' ')}"
      system(framework == :playwright ? { 'BASE_URL' => base_url } : {}, *command_args)
    end

    def command_exists?(command)
      system("which #{command} > /dev/null 2>&1")
    end

    def run_hook(hook)
      hook.call if hook.respond_to?(:call)
    end
  end
end

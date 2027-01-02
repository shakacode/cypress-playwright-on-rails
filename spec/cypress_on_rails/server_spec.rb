require 'cypress_on_rails/server'
require 'rbconfig'
require 'tempfile'
require 'thread'
require 'json'
require 'stringio'

RSpec.describe CypressOnRails::Server do
  describe 'port bind race' do
    before do
      allow($stderr).to receive(:write)
      CypressOnRails.configuration.server_port = nil
    end

    def requested_port(command)
      command[command.index('-p') + 1]
    end

    # Ruby's bind(2) errno message, as Puma and WEBrick surface it.
    def bind_failure_script(port)
      %{STDERR.puts('Address already in use - bind(2) for "127.0.0.1" port #{port}'); exit 1}
    end

    def set_server_output(server, output)
      server.instance_variable_set(:@server_output, +output)
      server.instance_variable_set(:@server_output_mutex, Mutex.new)
    end

    # A boot that starts a worker before losing the port. The worker inherits
    # the leader's process group and outlives it, so only a group signal
    # removes it. Its output goes to /dev/null so it does not hold the
    # capture pipes open once the leader is gone.
    def orphaning_bind_failure_script(pid_path, port)
      "child = Process.spawn(#{RbConfig.ruby.dump}, '-e', 'sleep 30', " \
        "out: File::NULL, err: File::NULL); " \
        "File.write(#{pid_path.dump}, child); " +
        bind_failure_script(port)
    end

    def recorded_child_pid(path)
      contents = File.read(path)
      contents.empty? ? nil : Integer(contents)
    rescue Errno::ENOENT
      nil
    end

    def wait_for_process_exit(pid, timeout = 5)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        begin
          Process.kill(0, pid)
        rescue Errno::ESRCH
          return true
        end
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.05
      end
    end

    def kill_leftover_process(pid)
      return unless pid

      Process.kill('KILL', pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    it 'respawns on a fresh port when an auto-selected port loses the bind race' do
      server = described_class.new(host: '127.0.0.1')
      ports = []
      spawns = 0
      allow(server).to receive(:run_command)
      allow(server).to receive(:spawn) do |*command, **options|
        spawns += 1
        port = requested_port(command)
        ports << port
        script = spawns == 1 ? bind_failure_script(port) : 'STDERR.write("Listening\n"); sleep 10'
        Process.spawn(RbConfig.ruby, '-e', script, **options)
      end
      allow(server).to receive(:server_responding?) { spawns >= 2 }

      server.open

      expect(spawns).to eq(2)
      expect(ports.first).not_to eq(ports.last)
      expect(ports.last).to eq(server.port.to_s)
    end

    it 'does not retry a bind failure when the port was configured explicitly' do
      server = described_class.new(host: '127.0.0.1', port: 4321)
      spawns = 0
      allow(server).to receive(:run_command)
      allow(server).to receive(:server_responding?).and_return(false)
      allow(server).to receive(:spawn) do |*command, **options|
        spawns += 1
        Process.spawn(RbConfig.ruby, '-e', bind_failure_script(requested_port(command)), **options)
      end

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('Address already in use')
        expect(error.message).not_to include('could not bind an auto-selected port')
      }
      expect(spawns).to eq(1)
    end

    it 'gives up after the bounded number of bind attempts' do
      server = described_class.new(host: '127.0.0.1')
      ports = []
      allow(server).to receive(:run_command)
      allow(server).to receive(:server_responding?).and_return(false)
      allow(server).to receive(:spawn) do |*command, **options|
        port = requested_port(command)
        ports << port
        Process.spawn(RbConfig.ruby, '-e', bind_failure_script(port), **options)
      end

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('could not bind an auto-selected port after 3 attempts')
        expect(error.message).to include('config.server_port')
        expect(error.message).to include('Address already in use')
      }
      expect(ports.length).to eq(described_class::PORT_ACQUISITION_ATTEMPTS)
      expect(ports.uniq.length).to eq(described_class::PORT_ACQUISITION_ATTEMPTS)
    end

    it 'does not retry an early exit that is not a bind failure' do
      server = described_class.new(host: '127.0.0.1')
      spawns = 0
      allow(server).to receive(:run_command)
      allow(server).to receive(:server_responding?).and_return(false)
      allow(server).to receive(:spawn) do |*_command, **options|
        spawns += 1
        Process.spawn(RbConfig.ruby, '-e', 'STDERR.write("some other boot failure\n"); exit 3', **options)
      end

      expect { server.open }.to raise_error(CypressOnRails::ServerError, /exit status 3/)
      expect(spawns).to eq(1)
    end

    it 'reselects the port when a competing server answers readiness after a lost bind race' do
      server = described_class.new(host: '127.0.0.1')
      ports = []
      spawns = 0
      allow(server).to receive(:run_command)
      allow(server).to receive(:spawn) do |*command, **options|
        spawns += 1
        port = requested_port(command)
        ports << port
        script = spawns == 1 ? bind_failure_script(port) : 'STDERR.write("Listening\n"); sleep 10'
        Process.spawn(RbConfig.ruby, '-e', script, **options)
      end
      # The process that won the final bind race already answers 200 on the
      # readiness path, so readiness alone cannot tell the servers apart.
      allow(server).to receive(:server_responding?).and_return(true)
      # Make the lost race observable before the first readiness probe.
      allow(Process).to receive(:waitpid2).and_wrap_original do |original, pid, flags|
        original.call(pid, spawns == 1 ? 0 : flags)
      end

      server.open

      expect(spawns).to eq(2)
      expect(ports.first).not_to eq(ports.last)
      expect(ports.last).to eq(server.port.to_s)
    end

    it 'terminates the failed attempt process group before respawning' do
      server = described_class.new(host: '127.0.0.1')
      child_pid_file = Tempfile.new('cypress_on_rails_orphan')
      spawns = 0
      allow(server).to receive(:run_command)
      # The surviving group keeps the failed attempt "running" until the
      # readiness timeout, so shorten it rather than waiting the full 30s.
      allow(server).to receive(:wait_for_server).and_wrap_original { |original| original.call(1) }
      allow(server).to receive(:spawn) do |*command, **options|
        spawns += 1
        script = if spawns == 1
          orphaning_bind_failure_script(child_pid_file.path, requested_port(command))
        else
          'STDERR.write("Listening\n"); sleep 10'
        end
        Process.spawn(RbConfig.ruby, '-e', script, **options)
      end
      allow(server).to receive(:server_responding?) { spawns >= 2 }

      server.open

      child_pid = recorded_child_pid(child_pid_file.path)
      expect(spawns).to eq(2)
      expect(child_pid).not_to be_nil
      expect(wait_for_process_exit(child_pid)).to be(true)
    ensure
      kill_leftover_process(recorded_child_pid(child_pid_file.path))
      child_pid_file.close!
    end

    it 'does not retry a bind failure reported for an unrelated port' do
      server = described_class.new(host: '127.0.0.1')
      spawns = 0
      allow(server).to receive(:run_command)
      allow(server).to receive(:server_responding?).and_return(false)
      allow(server).to receive(:spawn) do |*_command, **options|
        spawns += 1
        # A dependency lost its own port; the Rails listener never failed.
        Process.spawn(RbConfig.ruby, '-e', bind_failure_script(5432), **options)
      end

      expect(server.port).not_to eq(5432)
      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('port 5432')
        expect(error.message).not_to include('could not bind an auto-selected port')
      }
      expect(spawns).to eq(1)
    end

    it 'treats either bind-failure spelling of the listener port as a lost race' do
      server = described_class.new(host: '127.0.0.1')

      set_server_output(server, "Address already in use - bind(2) for \"127.0.0.1\" port #{server.port}\n")
      expect(server.send(:lost_port_bind_race?)).to be(true)

      set_server_output(server, "Errno::EADDRINUSE: Address already in use (tcp://127.0.0.1:#{server.port})\n")
      expect(server.send(:lost_port_bind_race?)).to be(true)
    end

    it 'ignores a bind failure that never names the listener port' do
      server = described_class.new(host: '127.0.0.1')

      set_server_output(server, "Address already in use - bind(2) for \"127.0.0.1\" port 5432\n")
      expect(server.send(:lost_port_bind_race?)).to be(false)

      # The listener port only shows up on an unrelated line.
      set_server_output(server, "Puma starting on port #{server.port}\n" \
                                "Address already in use - bind(2) for \"127.0.0.1\" port 5432\n")
      expect(server.send(:lost_port_bind_race?)).to be(false)
    end
  end

  describe 'port acquisition' do
    let(:server) { described_class.new(host: '127.0.0.1', port: 4321) }

    it 'retries when the detected port is claimed before it can be bound' do
      occupied = TCPServer.new(described_class::PORT_PROBE_HOST, 0)
      occupied_port = occupied.addr[1]
      detected = []
      allow(server).to receive(:detect_free_port).and_wrap_original do |original|
        port = detected.empty? ? occupied_port : original.call
        detected << port
        port
      end

      port = server.send(:find_available_port)

      expect(detected.first).to eq(occupied_port)
      expect(detected.length).to eq(2)
      expect(port).to eq(detected.last)
      expect(port).not_to eq(occupied_port)
    ensure
      occupied.close
    end

    it 'raises a ServerError after exhausting the bounded retries' do
      occupied = TCPServer.new(described_class::PORT_PROBE_HOST, 0)
      occupied_port = occupied.addr[1]
      attempts = 0
      allow(server).to receive(:detect_free_port) do
        attempts += 1
        occupied_port
      end

      expect { server.send(:find_available_port) }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('Unable to acquire a free port')
        expect(error.message).to include('Errno::EADDRINUSE')
        expect(error.message).to include('config.server_port')
      }
      expect(attempts).to eq(described_class::PORT_ACQUISITION_ATTEMPTS)
    ensure
      occupied.close
    end

    it 'acquires a bindable port when no server_port is configured' do
      CypressOnRails.configuration.server_port = nil

      acquired = described_class.new(host: '127.0.0.1')
      socket = TCPServer.new(described_class::PORT_PROBE_HOST, acquired.port)

      expect(socket.addr[1]).to eq(acquired.port)
    ensure
      socket.close if socket
    end
  end

  describe '#open' do
    let(:server) { described_class.new(host: '127.0.0.1', port: 4321) }

    before do
      allow($stderr).to receive(:write)
      allow(server).to receive(:server_responding?).and_return(false)
      allow(server).to receive(:run_command)
    end

    it 'wraps a direct spawn exception with command, unavailable status, and cleaned resources' do
      before_stop = spy('before server stop', call: nil)
      allow(CypressOnRails.configuration).to receive(:before_server_stop).and_return(before_stop)
      allow(server).to receive(:spawn).and_raise(Errno::ENOENT, 'bundle')

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('bundle exec rails server -p 4321 -b 127.0.0.1')
        expect(error.message).to include('process status unavailable')
        expect(error.message).to include('No such file or directory')
      }
      expect(ENV.fetch('CYPRESS', nil)).to be_nil
      expect(before_stop).not_to have_received(:call)
      expect(server.instance_variable_get(:@server_output_readers)).to all(satisfy { |reader| !reader.alive? })
    end

    it 'cleans a partial capture setup failure before spawning the server' do
      stdout_reader, stdout_writer = IO.pipe
      stderr_reader, stderr_writer = IO.pipe
      created_threads = []
      thread_count = 0
      allow(IO).to receive(:pipe).and_return([stdout_reader, stdout_writer], [stderr_reader, stderr_writer])
      allow(Thread).to receive(:new).and_wrap_original do |original, &block|
        thread_count += 1
        raise ThreadError, 'injected capture setup failure' if thread_count == 2

        thread = original.call(&block)
        created_threads << thread
        thread
      end

      expect { server.open }.to raise_error(ThreadError, 'injected capture setup failure')
      expect(ENV.fetch('CYPRESS', nil)).to be_nil
      expect([stdout_reader, stdout_writer, stderr_reader, stderr_writer]).to all(be_closed)
      expect(created_threads).to all(satisfy { |thread| !thread.alive? })
    end

    it 'reports an immediately exiting server with its command, status, and final output line' do
      spawn_exiting_child("#{(1..55).map { |number| "line #{number}" }.join("\n")}\nfinal diagnostic line\n")

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('bundle exec rails server -p 4321 -b 127.0.0.1')
        expect(error.message).to include('exit status 7')
        expect(error.message).to include("\nline 7\n")
        expect(error.message).not_to include("\nline 1\n")
        expect(error.message).to include('final diagnostic line')
        expect(error.message.lines.grep(/^line \d+$/).length).to eq(49)
      }
    end

    it 'keeps a reaped exit status across repeated near-deadline polls' do
      spawn_exiting_child("final diagnostic line\n")
      server.send(:spawn_server)

      begin
        sleep 0.01 until server.send(:server_exited?)

        expect(server.send(:server_exited?)).to be(true)
        error = server.send(:server_start_failure)
        expect(error).to be_a(CypressOnRails::ServerError)
        expect(error.message).to include('exit status 7')
      ensure
        server.send(:drain_server_output)
      end
    end

    it 'cleans a surviving process group after its fast launcher exits' do
      pid = 12_345
      prepare_lifecycle_server(pid)
      allow(server).to receive(:start_server_output_capture)
      allow(server).to receive(:spawn).and_return(pid)
      expect(Process).not_to receive(:getpgid)

      server.send(:spawn_server)
      server.instance_variable_set(:@server_exit_status, exited_process_status)
      allow(server).to receive(:process_group_exists?).and_return(false)

      expect(Process).to receive(:kill).with('TERM', -pid)
      expect(server.send(:stop_server, pid)).to eq(:terminal_group_signaled)
      expect(server.instance_variable_get(:@server_pgid)).to eq(pid)
    end

    it 'escalates a terminal leader process group to KILL after the bounded TERM wait' do
      pid = 12_345
      signals = []
      prepare_lifecycle_server(pid)
      server.instance_variable_set(:@server_pgid, pid)
      server.instance_variable_set(:@server_exit_status, exited_process_status)
      allow(Process).to receive(:kill) { |signal, target| signals << [signal, target] }
      expect(server).to receive(:process_group_exists?).and_return(true, true, false)
      allow(server).to receive(:monotonic_time).and_return(0.0, 10.0)
      allow(server).to receive(:sleep)

      expect(server.send(:stop_server, pid)).to eq(:terminal_group_signaled)

      expect(signals).to eq([['TERM', -pid], ['KILL', -pid]])
    end

    it 'escalates a live leader process group after the leader exits on TERM' do
      pid = 12_345
      signals = []
      polls = 0
      prepare_lifecycle_server(pid)
      status = exited_process_status
      server.instance_variable_set(:@server_pgid, pid)
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG) do
        polls += 1
        polls == 1 ? nil : [pid, status]
      end
      allow(Process).to receive(:kill) { |signal, target| signals << [signal, target] }
      expect(server).to receive(:process_group_exists?).and_return(true, true, false)
      allow(server).to receive(:monotonic_time).and_return(0.0, 10.0)
      allow(server).to receive(:sleep)

      expect(server.send(:stop_server, pid)).to eq(:signaled)

      expect(signals).to eq([['TERM', -pid], ['KILL', -pid]])
      expect(server.instance_variable_get(:@server_exit_status)).to eq(status)
      expect(polls).to eq(2)
    end

    it 'waits the configured timeout for TERM and a fixed grace after KILL' do
      pid = 12_345
      deadlines = []
      results = [false, true]
      CypressOnRails.configuration.server_shutdown_timeout = 2.5
      prepare_lifecycle_server(pid)
      server.instance_variable_set(:@server_pgid, pid)
      server.instance_variable_set(:@server_exit_status, exited_process_status)
      allow(Process).to receive(:kill)
      allow(server).to receive(:monotonic_time).and_return(0.0)
      allow(server).to receive(:wait_for_server_group_exit) do |deadline|
        deadlines << deadline
        results.shift
      end

      expect(server.send(:stop_server, pid)).to eq(:terminal_group_signaled)

      # Bounds the whole stop at timeout + grace, not at twice the timeout.
      expect(deadlines).to eq([2.5, described_class::SERVER_KILL_GRACE_TIMEOUT])
    end

    it 'falls back to the built-in stop timeout when the configured value is unusable' do
      allow(CypressOnRails.configuration).to receive(:server_shutdown_timeout).and_return(nil)

      expect(server.send(:server_shutdown_timeout)).to eq(described_class::SERVER_STOP_TIMEOUT)
    end

    it 'KILLs and reaps a TERM-ignoring server within the configured shutdown timeout' do
      shutdown_timeout = 0.5
      CypressOnRails.configuration.server_shutdown_timeout = shutdown_timeout
      trap_installed = Queue.new
      allow(server).to receive(:capture_server_output).and_wrap_original do |original, output|
        original.call(output).tap { trap_installed << true }
      end
      spawn_term_ignoring_child

      pid = server.send(:spawn_server)
      trap_installed.pop

      result = Timeout.timeout(shutdown_timeout + 5) { server.send(:stop_server, pid) }

      expect(result).to eq(:signaled)
      status = server.instance_variable_get(:@server_exit_status)
      expect(status).to be_a(Process::Status)
      expect(status.termsig).to eq(Signal.list.fetch('KILL'))
      expect(server.send(:process_exists?, pid)).to be(false)
    end

    it 'treats an externally reaped server as terminal with unavailable status without TERM' do
      prepare_lifecycle_server(12_345)
      allow(Process).to receive(:waitpid2).with(12_345, Process::WNOHANG).and_raise(Errno::ECHILD)
      allow(server).to receive(:process_exists?).and_return(true)
      allow(server).to receive(:send_term_signal)

      error = server.send(:server_start_timeout_failure, 30)

      expect(error.message).to include('process status unavailable')
      expect(server).not_to have_received(:send_term_signal)
    end

    it 'reports a timeout-boundary zombie exit status without TERM' do
      pid = 12_345
      prepare_lifecycle_server(pid)
      status = exited_process_status
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG).and_return([pid, status])
      allow(server).to receive(:process_exists?).and_return(true)
      allow(server).to receive(:send_term_signal)

      error = server.send(:server_start_timeout_failure, 30)

      expect(error.message).to include('exit status 7')
      expect(server).not_to have_received(:send_term_signal)
    end

    it 'refreshes timeout status when stop reaps the server before TERM' do
      pid = 12_345
      polls = 0
      prepare_lifecycle_server(pid)
      status = exited_process_status
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG) do
        polls += 1
        polls == 1 ? nil : [pid, status]
      end
      allow(server).to receive(:process_exists?).and_return(true)
      allow(server).to receive(:send_term_signal)

      error = server.send(:server_start_timeout_failure, 30)

      expect(error.message).to include('exit status 7')
      expect(server).not_to have_received(:send_term_signal)
      expect(polls).to eq(2)
    end

    it 'retains a reaped status before delivering an interrupted timeout' do
      pid = 12_345
      prepare_lifecycle_server(pid)
      status = exited_process_status
      target = Thread.current
      interrupt = Queue.new
      interrupter = Thread.new do
        interrupt.pop
        target.raise Timeout::Error
      end
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG) do
        interrupt << true
        sleep 0.01
        [pid, status]
      end

      expect { server.send(:server_exited?) }.to raise_error(Timeout::Error)
      expect(server.instance_variable_get(:@server_exit_status)).to eq(status)
    ensure
      interrupter.join
    end

    it 'caches a reaped status through a real readiness timeout' do
      pid = 12_345
      polls = 0
      prepare_lifecycle_server(pid)
      status = exited_process_status
      allow(server).to receive(:server_responding?).and_return(false)
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG) do
        polls += 1
        if polls == 1
          result = [pid, status]
          sleep 0.02
          result
        else
          raise Errno::ECHILD
        end
      end

      expect { server.send(:wait_for_server, 0.001) }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('exit status 7')
      }
      expect(server.instance_variable_get(:@server_exit_status)).to eq(status)
      expect(polls).to eq(1)
    end

    it 'rejects a readiness response once the server and its process group are gone' do
      pid = 12_345
      prepare_lifecycle_server(pid)
      server.instance_variable_set(:@server_pgid, pid)
      allow(server).to receive(:server_responding?).and_return(true)
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG).and_return([pid, exited_process_status])
      allow(server).to receive(:process_group_exists?).and_return(false)

      expect { server.send(:wait_for_server, 5) }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('exited during startup with exit status 7')
      }
    end

    it 'accepts a readiness response while the process group outlives its launcher' do
      pid = 12_345
      prepare_lifecycle_server(pid)
      server.instance_variable_set(:@server_pgid, pid)
      allow(server).to receive(:server_responding?).and_return(true)
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG).and_return([pid, exited_process_status])
      allow(server).to receive(:process_group_exists?).and_return(true)

      expect(server.send(:wait_for_server, 5)).to be_nil
    end

    it 'drops output from a reader that outlived its spawn attempt' do
      server.send(:start_server_output_capture)
      stale_token = server.instance_variable_get(:@server_output_token)
      server.send(:capture_server_output, "first attempt\n", stale_token)
      server.send(:drain_server_output)

      # A bind-race respawn starts a fresh capture while the previous
      # attempt's killed reader may still be winding down.
      server.send(:start_server_output_capture)
      server.send(:capture_server_output, "trailing byte from the first attempt\n", stale_token)
      server.send(:capture_server_output, "second attempt\n")

      expect(server.send(:recent_server_output)).to eq("second attempt\n")
    ensure
      server.send(:drain_server_output)
    end

    it 'does not KILL after a wait has already reaped the server' do
      pid = 12_345
      signals = []
      prepare_lifecycle_server(pid)
      status = exited_process_status
      allow(server).to receive(:send_term_signal)
      allow(server).to receive(:safe_kill_process) { |signal, _pid| signals << signal }
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG).and_return([pid, status])
      expect(Process).not_to receive(:wait).with(pid)
      expect(Timeout).not_to receive(:timeout).with(10)

      server.send(:stop_server, pid)

      expect(signals).not_to include('KILL')
      expect(server.instance_variable_get(:@server_exit_status)).to eq(status)
    end

    it 'skips KILL when the pre-KILL guard finds ECHILD after TERM' do
      pid = 12_345
      polls = 0
      signals = []
      prepare_lifecycle_server(pid)
      allow(Process).to receive(:waitpid2).with(pid, Process::WNOHANG) do
        polls += 1
        polls == 1 ? nil : raise(Errno::ECHILD)
      end
      allow(server).to receive(:send_term_signal) { signals << 'TERM' }
      allow(server).to receive(:safe_kill_process) { |signal, _pid| signals << signal }
      allow(server).to receive(:wait_for_server_exit).and_return(false)

      server.send(:stop_server, pid)

      expect(signals).to eq(['TERM'])
      expect(polls).to eq(2)
      expect(server.instance_variable_get(:@server_status_unavailable)).to be(true)
    end

    it 'sends exactly one KILL when the pre-KILL guard remains live' do
      pid = 12_345
      signals = []
      prepare_lifecycle_server(pid)
      allow(server).to receive(:server_exited?).and_return(false)
      allow(server).to receive(:send_term_signal) { signals << 'TERM' }
      allow(server).to receive(:send_kill_signal) { signals << 'KILL' }
      allow(server).to receive(:wait_for_server_exit).and_return(false, true)

      server.send(:stop_server, pid)

      expect(signals).to eq(['TERM', 'KILL'])
      expect(server).to have_received(:send_kill_signal).once.with(pid)
    end

    it 'returns false without a negative sleep when the deadline passes between clock reads' do
      sleeps = []
      allow(server).to receive(:server_exited?).and_return(false)
      allow(server).to receive(:monotonic_time).and_return(0.999, 1.001)
      allow(server).to receive(:sleep) { |duration| sleeps << duration }

      expect(server.send(:wait_for_server_exit, 1.0)).to be(false)
      expect(sleeps).to all(be >= 0)
    end

    it 'bounds a pathological output line without losing the final diagnostic line' do
      spawn_exiting_child("#{'a' * 8_192}\nfinal diagnostic line\n")

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('final diagnostic line')
        expect(error.message.bytesize).to be < 5_000
      }
    end

    it 'keeps a multibyte startup-output tail valid and serializable' do
      final_diagnostic = "final diagnostic line\n"
      tail = "#{'b' * (4_094 - final_diagnostic.bytesize)}#{final_diagnostic}"
      spawn_exiting_child("#{'a' * 10}€#{tail}")

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message.encoding).to eq(Encoding::UTF_8)
        expect(error.message).to be_valid_encoding
        expect(error.message).to include('final diagnostic line')
        expect { JSON.generate(error.message) }.not_to raise_error
      }
    end

    it 'reports a live server readiness timeout with its command, running status, and output' do
      captured_output = Queue.new
      signal_attempts = 0
      allow(server).to receive(:capture_server_output).and_wrap_original do |original, output|
        original.call(output).tap { captured_output << true }
      end
      allow(server).to receive(:send_term_signal).and_wrap_original do |original, pid|
        signal_attempts += 1
        original.call(pid)
      end
      allow(server).to receive(:server_responding?) do
        captured_output.pop
        raise Timeout::Error
      end
      spawn_running_child("still starting\n")
      allow(Timeout).to receive(:timeout).and_wrap_original do |original, timeout, exception_class = nil, &block|
        if timeout == 30
          expect(exception_class).to eq(Timeout::Error)
          block.call
        else
          original.call(timeout, exception_class, &block)
        end
      end

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('bundle exec rails server -p 4321 -b 127.0.0.1')
        expect(error.message).to include('process status running')
        expect(error.message).to include('still starting')
      }
      expect(signal_attempts).to eq(1)
    end

    it 'runs the stop hook before signaling a live readiness timeout' do
      captured_output = Queue.new
      events = []
      allow(CypressOnRails.configuration).to receive(:before_server_stop).and_return(-> { events << :hook })
      allow(server).to receive(:capture_server_output).and_wrap_original do |original, output|
        original.call(output).tap { captured_output << true }
      end
      allow(server).to receive(:server_responding?) do
        captured_output.pop
        raise Timeout::Error
      end
      allow(server).to receive(:send_term_signal).and_wrap_original do |original, pid|
        events << :term
        original.call(pid)
      end
      spawn_running_child("final diagnostic line\n")
      allow(Timeout).to receive(:timeout).and_wrap_original do |original, timeout, exception_class = nil, &block|
        if timeout == 30
          expect(exception_class).to eq(Timeout::Error)
          block.call
        else
          original.call(timeout, exception_class, &block)
        end
      end

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('bundle exec rails server -p 4321 -b 127.0.0.1')
        expect(error.message).to include('process status running')
        expect(error.message).to include('final diagnostic line')
      }
      expect(events).to eq([:hook, :term])
    end

    it 'drains a lagging reader before building a live-timeout error' do
      reader_entered = Queue.new
      release_reader = Queue.new
      term_started = Queue.new
      allow(server).to receive(:capture_server_output).and_wrap_original do |original, output|
        reader_entered << true
        release_reader.pop
        original.call(output)
      end
      allow(server).to receive(:server_responding?) do
        reader_entered.pop
        raise Timeout::Error
      end
      allow(server).to receive(:send_term_signal).and_wrap_original do |original, pid|
        term_started << true
        original.call(pid)
      end
      spawn_running_child("final diagnostic line\n")
      allow(Timeout).to receive(:timeout).and_wrap_original do |original, timeout, exception_class = nil, &block|
        if timeout == 30
          expect(exception_class).to eq(Timeout::Error)
          block.call
        else
          original.call(timeout, exception_class, &block)
        end
      end

      result = Queue.new
      opening = Thread.new do
        begin
          server.open
        rescue StandardError => error
          result << error
        end
      end
      term_started.pop
      release_reader << true
      error = result.pop
      opening.join

      expect(error).to be_a(CypressOnRails::ServerError)
      expect(error.message).to include('final diagnostic line')
      expect(term_started.size).to eq(0)
    end

    it 'captures final output after terminal forwarding raises EPIPE' do
      allow($stderr).to receive(:write).and_raise(Errno::EPIPE)
      spawn_exiting_child("first output\n", "sleep 0.05; STDERR.write('final diagnostic line\\n')")

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('final diagnostic line')
      }
    end

    it 'captures diagnostics when terminal forwarding raises an encoding error' do
      allow($stderr).to receive(:write) { |chunk| chunk.encode(Encoding::US_ASCII) }
      spawn_exiting_child("€ final diagnostic line\n")

      expect { server.open }.to raise_error(CypressOnRails::ServerError) { |error|
        expect(error.message).to include('final diagnostic line')
      }
      expect(server.instance_variable_get(:@server_output_forwarders)).to all(satisfy { |thread| !thread.alive? })
    end

    it 'forwards every burst byte after a healthy slow terminal catches up' do
      output = "#{'a' * (1_024 * 18)}final diagnostic line\n"
      captured_bytes = 0
      capture_ready = Queue.new
      sink_started = Queue.new
      release_sink = Queue.new
      received = +''.b
      first_write = true
      allow(server).to receive(:capture_server_output).and_wrap_original do |original, chunk|
        original.call(chunk)
        captured_bytes += chunk.bytesize
        capture_ready << true if captured_bytes >= 1_024 * 18
      end
      allow($stderr).to receive(:write) do |chunk|
        if first_write
          first_write = false
          sink_started << true
          release_sink.pop
        end
        received << chunk
      end
      spawn_exiting_child(output)

      result = Queue.new
      opening = Thread.new do
        begin
          server.open
        rescue StandardError => error
          result << error
        end
      end
      sink_started.pop
      capture_ready.pop
      release_sink << true
      error = result.pop
      opening.join

      expect(error).to be_a(CypressOnRails::ServerError)
      expect(received).to eq(output.b)
    end

    it 'drains every byte to a healthy continuously slow terminal within the drain budget' do
      output = "#{'a' * (1_024 * 18)}final diagnostic line\n"
      received = +''.b
      allow($stderr).to receive(:write) do |chunk|
        received << chunk
        sleep 0.01
      end
      spawn_exiting_child(output)

      expect { server.open }.to raise_error(CypressOnRails::ServerError)

      expect(received).to eq(output.b)
      expect(server.instance_variable_get(:@server_output_forwarders)).to all(satisfy { |thread| !thread.alive? })
    end

    it 'keeps the final diagnostic when a terminal remains stalled beyond the forwarding backlog' do
      sink_started = Queue.new
      never_release_sink = Queue.new
      output = "#{'a' * (1_024 * 18)}final diagnostic line\n"
      allow($stderr).to receive(:write) do
        sink_started << true
        never_release_sink.pop
      end
      spawn_exiting_child(output)

      result = Queue.new
      opening = Thread.new do
        begin
          server.open
        rescue StandardError => error
          result << error
        end
      end
      sink_started.pop
      error = Timeout.timeout(3) { result.pop }
      opening.join(1)

      expect(error).to be_a(CypressOnRails::ServerError)
      expect(error.message).to include('final diagnostic line')
      expect(opening).not_to be_alive
      expect(server.instance_variable_get(:@server_output_readers)).to all(satisfy { |reader| !reader.alive? })
      expect(server.instance_variable_get(:@server_output_forwarders)).to all(satisfy { |forwarder| !forwarder.alive? })
    end

    it 'keeps the final diagnostic when a terminal drains the forwarding queue gradually' do
      sink_started = Queue.new
      output = "#{'a' * (1_024 * 48)}final diagnostic line\n"
      reader = StringIO.new(output)
      queue = SizedQueue.new(described_class::SERVER_OUTPUT_FORWARD_QUEUE_SIZE)
      allow($stderr).to receive(:write) do
        sink_started << true
        sleep 0.02
      end
      server.instance_variable_set(:@server_output, +'')
      server.instance_variable_set(:@server_output_mutex, Mutex.new)
      server.instance_variable_set(:@server_output_streams, [[reader, queue, $stderr]])
      server.instance_variable_set(:@server_output_readers, [server.send(:start_server_output_reader, reader, queue)])
      server.instance_variable_set(:@server_output_forwarders, [server.send(:start_server_output_forwarder, queue, $stderr)])

      sink_started.pop
      server.send(:drain_server_output)

      expect(server.send(:recent_server_output)).to include('final diagnostic line')
      expect(server.instance_variable_get(:@server_output_readers)).to all(satisfy { |thread| !thread.alive? })
      expect(server.instance_variable_get(:@server_output_forwarders)).to all(satisfy { |thread| !thread.alive? })
    end

    it 'retains a chunk already read by a capture reader while draining' do
      entered_capture = Queue.new
      release_capture = Queue.new
      allow(server).to receive(:capture_server_output).and_wrap_original do |original, output|
        entered_capture << true
        release_capture.pop
        original.call(output)
      end
      spawn_exiting_child("final diagnostic line\n")

      pid = server.send(:spawn_server)
      entered_capture.pop
      draining = Thread.new { server.send(:drain_server_output) }
      sleep 0.05
      release_capture << true
      draining.join
      Process.wait(pid)

      expect(server.send(:recent_server_output)).to include('final diagnostic line')
    end

    def spawn_exiting_child(output, after_output = nil)
      allow(server).to receive(:spawn) do |*_command, **options|
        script = ["STDERR.write(#{output.dump})", after_output, 'exit 7'].compact.join('; ')
        Process.spawn(RbConfig.ruby, '-e', script, **options)
      end
    end

    # A child that installs a no-op TERM handler and keeps sleeping, so only
    # KILL can end it.
    def spawn_term_ignoring_child
      allow(server).to receive(:spawn) do |*_command, **options|
        script = "Signal.trap('TERM') {}; STDERR.write(\"trap installed\\n\"); loop { sleep 1 }"
        Process.spawn(RbConfig.ruby, '-e', script, **options)
      end
    end

    def spawn_running_child(output)
      allow(server).to receive(:spawn) do |*_command, **options|
        Process.spawn(RbConfig.ruby, '-e', "STDERR.write(#{output.dump}); sleep 10", **options)
      end
    end

    def prepare_lifecycle_server(pid)
      server.instance_variable_set(:@server_pid, pid)
      server.instance_variable_set(:@server_command, ['bundle', 'exec', 'rails', 'server'])
      server.instance_variable_set(:@server_exit_status, nil)
      server.instance_variable_set(:@server_status_unavailable, false)
      server.instance_variable_set(:@server_stopped, false)
      server.instance_variable_set(:@server_output, +'')
      server.instance_variable_set(:@server_output_mutex, Mutex.new)
      server.instance_variable_set(:@server_output_streams, [])
      server.instance_variable_set(:@server_output_readers, [])
      server.instance_variable_set(:@server_output_forwarders, [])
    end

    def exited_process_status
      pid = Process.spawn(RbConfig.ruby, '-e', 'exit 7')
      Process.wait2(pid).last
    end
  end

  describe '#with_server' do
    let(:server) { described_class.new(host: '127.0.0.1', port: 4321) }

    before do
      allow($stdout).to receive(:write)
      allow($stderr).to receive(:write)
    end

    def spawn_live_child
      allow(server).to receive(:spawn) do |*_command, **options|
        Process.spawn(RbConfig.ruby, '-e', 'STDERR.write("Listening\n"); sleep 30', **options)
      end
    end

    def spawn_term_ignoring_child_for(target_server)
      allow(target_server).to receive(:spawn) do |*_command, **options|
        script = "Signal.trap('TERM') {}; STDERR.write(\"trap installed\\n\"); loop { sleep 1 }"
        Process.spawn(RbConfig.ruby, '-e', script, **options)
      end
    end

    it 'raises ArgumentError without starting the server when called without a block' do
      before_start = spy('before server start', call: nil)
      allow(CypressOnRails.configuration).to receive(:before_server_start).and_return(before_start)
      allow(server).to receive(:spawn)

      expect { server.with_server }.to raise_error(ArgumentError, /requires a block/)
      expect(before_start).not_to have_received(:call)
      expect(server).not_to have_received(:spawn)
      expect(ENV.fetch('CYPRESS', nil)).to be_nil
    end

    it 'yields frozen server info, returns the block result, and stops the process group on normal exit' do
      spawn_live_child
      allow(server).to receive(:server_responding?).and_return(true)
      yielded = nil

      result = server.with_server do |info|
        yielded = info
        expect(server.send(:process_group_exists?)).to be(true)
        :custom_runner_result
      end

      expect(result).to eq(:custom_runner_result)
      expect(yielded).to be_frozen
      expect(yielded.to_h).to eq(
        host: '127.0.0.1',
        port: 4321,
        pid: yielded.pid,
        pgid: yielded.pid,
        base_url: 'http://127.0.0.1:4321'
      )
      expect(yielded.pid).to be_a(Integer)
      expect(server.send(:process_group_exists?)).to be(false)
      expect(ENV.fetch('CYPRESS', nil)).to be_nil
    end

    it 'yields the rebound port, base_url, pid, and pgid after a lost bind race' do
      CypressOnRails.configuration.server_port = nil
      auto_server = described_class.new(host: '127.0.0.1')
      spawns = 0
      pids = []
      allow(auto_server).to receive(:spawn) do |*command, **options|
        spawns += 1
        port = command[command.index('-p') + 1]
        script = if spawns == 1
          %{STDERR.puts('Address already in use - bind(2) for "127.0.0.1" port #{port}'); exit 1}
        else
          'STDERR.write("Listening\n"); sleep 30'
        end
        Process.spawn(RbConfig.ruby, '-e', script, **options).tap { |pid| pids << pid }
      end
      allow(auto_server).to receive(:server_responding?) { spawns >= 2 }

      yielded = nil
      auto_server.with_server { |info| yielded = info }

      expect(spawns).to eq(2)
      expect(yielded.port).to eq(auto_server.port)
      expect(yielded.base_url).to eq("http://127.0.0.1:#{auto_server.port}")
      expect(yielded.pid).to eq(pids.last)
      expect(yielded.pgid).to eq(pids.last)
    end

    it 'stops the server, runs before_server_stop, and propagates the exception when the block raises' do
      before_stop = spy('before server stop', call: nil)
      allow(CypressOnRails.configuration).to receive(:before_server_stop).and_return(before_stop)
      spawn_live_child
      allow(server).to receive(:server_responding?).and_return(true)

      expect do
        server.with_server { raise 'runner failed' }
      end.to raise_error(RuntimeError, 'runner failed')

      expect(before_stop).to have_received(:call).once
      expect(server.send(:process_group_exists?)).to be(false)
      expect(ENV.fetch('CYPRESS', nil)).to be_nil
    end

    it 'still stops the server and rolls back the transaction when before_server_stop raises' do
      connection = double('ActiveRecordConnection', transaction_open?: true)
      allow(connection).to receive(:begin_transaction)
      allow(connection).to receive(:rollback_transaction)
      stub_const('ActiveRecord::Base', double('ActiveRecord::Base', connection: connection))
      allow(CypressOnRails.configuration).to receive(:before_server_stop).and_return(-> { raise 'stop hook failed' })
      spawn_live_child
      allow(server).to receive(:server_responding?).and_return(true)

      expect { server.with_server { :ok } }.to raise_error(RuntimeError, 'stop hook failed')

      expect(connection).to have_received(:begin_transaction).with(joinable: false)
      expect(connection).to have_received(:rollback_transaction).once
      expect(server.send(:process_group_exists?)).to be(false)
      expect(ENV.fetch('CYPRESS', nil)).to be_nil
    end

    it 'does not roll back a caller transaction when startup fails before opening its own transaction' do
      connection = double('ActiveRecordConnection', transaction_open?: true)
      allow(connection).to receive(:begin_transaction)
      allow(connection).to receive(:rollback_transaction)
      stub_const('ActiveRecord::Base', double('ActiveRecord::Base', connection: connection))
      allow(CypressOnRails.configuration).to receive(:after_server_start).and_return(-> { raise 'after_start failed' })
      spawn_live_child
      allow(server).to receive(:server_responding?).and_return(true)

      expect { server.with_server { :ok } }.to raise_error(RuntimeError, 'after_start failed')

      expect(connection).not_to have_received(:begin_transaction)
      expect(connection).not_to have_received(:rollback_transaction)
      expect(server.send(:process_group_exists?)).to be(false)
      expect(ENV.fetch('CYPRESS', nil)).to be_nil
    end

    it 'rejects reentrant calls on the same instance without losing ownership of the running server' do
      spawn_live_child
      allow(server).to receive(:server_responding?).and_return(true)
      outer_pid = nil

      server.with_server do |info|
        outer_pid = info.pid
        expect { server.with_server { :nested } }.to raise_error(CypressOnRails::ServerError, /already running/)
        expect(server.send(:process_exists?, outer_pid)).to be(true)
      end

      expect(server.send(:process_exists?, outer_pid)).to be(false)
      expect(server.send(:process_group_exists?)).to be(false)
      expect(ENV.fetch('CYPRESS', nil)).to be_nil
    end

    it 'allows reusing the same Server instance after a startup failure' do
      attempts = 0
      allow(server).to receive(:spawn) do |*_command, **options|
        attempts += 1
        raise Errno::ENOENT, 'bundle' if attempts == 1

        Process.spawn(RbConfig.ruby, '-e', 'STDERR.write("Listening\n"); sleep 30', **options)
      end
      allow(server).to receive(:server_responding?).and_return(true)

      expect { server.with_server { :first } }.to raise_error(CypressOnRails::ServerError, /failed to spawn/)
      expect(server.with_server { :second }).to eq(:second)
      expect(server.send(:process_group_exists?)).to be(false)
    end

    it 'escalates to KILL within server_shutdown_timeout when the block raises against a TERM-ignoring server' do
      shutdown_timeout = 0.5
      CypressOnRails.configuration.server_shutdown_timeout = shutdown_timeout
      trap_installed = Queue.new
      allow(server).to receive(:capture_server_output).and_wrap_original do |original, output, token = nil|
        (token ? original.call(output, token) : original.call(output)).tap { trap_installed << true }
      end
      allow(server).to receive(:server_responding?).and_return(true)
      spawn_term_ignoring_child_for(server)

      yielded_pid = nil
      Timeout.timeout(shutdown_timeout + 5) do
        expect do
          server.with_server do |info|
            yielded_pid = info.pid
            trap_installed.pop
            raise 'boom after trap installed'
          end
        end.to raise_error(RuntimeError, 'boom after trap installed')
      end

      status = server.instance_variable_get(:@server_exit_status)
      expect(status).to be_a(Process::Status)
      expect(status.termsig).to eq(Signal.list.fetch('KILL'))
      expect(server.send(:process_exists?, yielded_pid)).to be(false)
      expect(server.send(:process_group_exists?)).to be(false)
    end
  end

  describe 'test runner environment' do
    before { allow($stdout).to receive(:write) }

    it 'passes the managed server URL to Playwright in BASE_URL' do
      server = described_class.new(framework: :playwright, host: '127.0.0.1', port: 4321)
      allow(server).to receive(:system).and_return(true)

      expect(server.send(:run_command, %w[npx playwright test], 'Running playwright tests')).to be(true)
      expect(server).to have_received(:system)
        .with({ 'BASE_URL' => 'http://127.0.0.1:4321' }, 'npx', 'playwright', 'test')
    end

    it 'leaves the Cypress environment alone, Cypress gets the URL through --config' do
      server = described_class.new(framework: :cypress, host: '127.0.0.1', port: 4321)
      allow(server).to receive(:system).and_return(true)

      server.send(:run_command, %w[npx cypress run], 'Running cypress tests')
      expect(server).to have_received(:system).with({}, 'npx', 'cypress', 'run')
    end
  end
end

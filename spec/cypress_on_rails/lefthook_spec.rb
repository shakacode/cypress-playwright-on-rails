# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'yaml'

# rubocop:disable-next RSpec/DescribeClass
RSpec.describe 'Lefthook Git hooks' do
  let(:project_root) { File.expand_path('../..', __dir__) }
  let(:lefthook_config_path) { File.join(project_root, 'lefthook.yml') }
  let(:newline_script_path) { File.join(project_root, 'script/check_staged_newlines.rb') }
  let(:lefthook_config) { YAML.safe_load_file(lefthook_config_path) }

  def find_executable(name)
    ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).each do |dir|
      candidate = File.join(dir, name)
      return candidate if File.executable?(candidate) && !File.directory?(candidate)
    end
    nil
  end

  describe 'lefthook.yml configuration' do
    it 'defines parallel pre-commit RuboCop and trailing-newline checks' do
      pre_commit = lefthook_config.fetch('pre-commit')
      commands = pre_commit.fetch('commands')

      expect(pre_commit['parallel']).to be(true)
      expect(commands.dig('rubocop', 'run')).to include('bundle exec rubocop', '--force-exclusion', '{staged_files}')
      expect(commands.dig('trailing-newlines', 'run')).to eq('ruby script/check_staged_newlines.rb {staged_files}')
    end

    it 'defines parallel pre-push fast RSpec and lint checks excluding specs_e2e' do
      pre_push = lefthook_config.fetch('pre-push')
      commands = pre_push.fetch('commands')

      expect(pre_push['parallel']).to be(true)
      expect(commands.dig('rspec', 'run')).to eq('bundle exec rspec')
      expect(commands.dig('lint', 'run')).to eq('bundle exec rake lint check_newlines')
      expect(commands.dig('rspec', 'run')).not_to include('specs_e2e')
    end
  end

  describe 'script/check_staged_newlines.rb' do
    let(:repo_dir) { Dir.mktmpdir }

    before do
      FileUtils.mkdir_p(File.join(repo_dir, 'script'))
      FileUtils.mkdir_p(File.join(repo_dir, 'rakelib'))
      FileUtils.cp(newline_script_path, File.join(repo_dir, 'script/check_staged_newlines.rb'))
      FileUtils.cp(File.join(project_root, 'rakelib/newline_checker.rb'), File.join(repo_dir, 'rakelib'))
    end

    after do
      FileUtils.remove_entry(repo_dir) if File.directory?(repo_dir)
    end

    def write_repo_file(relative_path, contents)
      full_path = File.join(repo_dir, relative_path)
      FileUtils.mkdir_p(File.dirname(full_path))
      File.binwrite(full_path, contents)
      full_path
    end

    def run_newline_script(*paths)
      Open3.capture3(RbConfig.ruby, File.join(repo_dir, 'script/check_staged_newlines.rb'), *paths, chdir: repo_dir)
    end

    it 'exits successfully when no paths are passed' do
      stdout, stderr, status = run_newline_script

      expect(status).to be_success, stdout + stderr
    end

    it 'allows staged binary files that fix_newlines cannot repair' do
      write_repo_file('image.png', "\x89PNG\x1A")

      stdout, stderr, status = run_newline_script('image.png')

      expect(status).to be_success, stdout + stderr
    end

    it 'rejects staged extensionless text files missing a final newline' do
      write_repo_file('Gemfile', 'source "https://rubygems.org"')

      stdout, stderr, status = run_newline_script('Gemfile')

      expect(status).not_to be_success
      expect(stdout + stderr).to include('Gemfile', 'bundle exec rake fix_newlines')
    end

    it 'rejects a staged extensionless script missing a final newline' do
      write_repo_file('.agents/shaka/bin/validate', "#!/usr/bin/env bash\nexit 0")

      stdout, stderr, status = run_newline_script('.agents/shaka/bin/validate')

      expect(status).not_to be_success
      expect(stdout + stderr).to include('.agents/shaka/bin/validate')
    end

    it 'allows a staged extensionless file that is not a script' do
      write_repo_file('LICENSE', 'MIT')

      stdout, stderr, status = run_newline_script('LICENSE')

      expect(status).to be_success, stdout + stderr
    end

    it 'ignores staged paths excluded from the newline rake tasks' do
      write_repo_file('specs_e2e/rails_6_1/config/no_newline.yml', 'key: value')

      stdout, stderr, status = run_newline_script('specs_e2e/rails_6_1/config/no_newline.yml')

      expect(status).to be_success, stdout + stderr
    end

    it 'handles filenames with spaces, quotes, and leading dashes' do
      write_repo_file("sub dir/my file's.rb", "puts 1\n")
      write_repo_file('-dash file.rb', 'puts 2')

      stdout, stderr, status = run_newline_script("sub dir/my file's.rb", '-dash file.rb')

      expect(status).not_to be_success
      expect(stdout + stderr).to include('-dash file.rb')
      expect(stdout + stderr).not_to include("my file's.rb")
    end
  end

  describe 'end-to-end lefthook integration' do
    let(:lefthook_bin) { find_executable('lefthook') }
    let(:repo_dir) { Dir.mktmpdir }
    let(:hook_env) { { 'BUNDLE_GEMFILE' => File.join(project_root, 'Gemfile') } }

    before do
      skip 'lefthook is not installed on PATH' unless lefthook_bin

      setup_temp_repo
    end

    after do
      FileUtils.remove_entry(repo_dir) if File.directory?(repo_dir)
    end

    def run_unbundled(env = {}, *cmd, chdir: repo_dir)
      if defined?(Bundler)
        Bundler.with_unbundled_env { Open3.capture3(env, *cmd, chdir: chdir) }
      else
        Open3.capture3(env, *cmd, chdir: chdir)
      end
    end

    def setup_temp_repo
      FileUtils.mkdir_p(File.join(repo_dir, 'script'))
      FileUtils.mkdir_p(File.join(repo_dir, 'rakelib'))
      %w[lefthook.yml .rubocop.yml .rubocop_todo.yml].each do |file|
        FileUtils.cp(File.join(project_root, file), File.join(repo_dir, file))
      end
      FileUtils.cp(newline_script_path, File.join(repo_dir, 'script/check_staged_newlines.rb'))
      FileUtils.cp(File.join(project_root, 'rakelib/newline_checker.rb'), File.join(repo_dir, 'rakelib'))

      run_git('init', '-q')
      run_git('config', 'user.email', 'test@example.com')
      run_git('config', 'user.name', 'Test User')
      stdout, stderr, status = run_unbundled({}, lefthook_bin, 'install')
      raise "lefthook install failed: #{stdout}#{stderr}" unless status.success?
    end

    def run_git(*args)
      stdout, stderr, status = run_unbundled({}, 'git', *args)
      raise "git #{args.join(' ')} failed: #{stdout}#{stderr}" unless status.success?
    end

    def write_repo_file(relative_path, contents)
      full_path = File.join(repo_dir, relative_path)
      FileUtils.mkdir_p(File.dirname(full_path))
      File.binwrite(full_path, contents)
    end

    def attempt_commit(message)
      run_unbundled(hook_env, 'git', 'commit', '-m', message)
    end

    it 'passes lefthook validate on the repository config' do
      stdout, stderr, status = run_unbundled({}, lefthook_bin, 'validate', chdir: project_root)

      expect(status).to be_success, stdout + stderr
    end

    it 'blocks committing a Ruby file with a RuboCop violation with a clear message' do
      write_repo_file('lib/bad_style.rb', "def foo\n  unused = 1   \nend\n")
      run_git('add', 'lib/bad_style.rb')

      stdout, stderr, status = attempt_commit('test rubocop violation')
      output = stdout + stderr

      expect(status).not_to be_success
      expect(output).to include('Layout/TrailingWhitespace', 'RuboCop failed')
    end

    it 'blocks committing a file missing a trailing newline, including spaced filenames' do
      write_repo_file("docs/my note's.md", '# Hello')
      run_git('add', "docs/my note's.md")

      stdout, stderr, status = attempt_commit('test missing newline')
      output = stdout + stderr

      expect(status).not_to be_success
      expect(output).to include("docs/my note's.md", 'bundle exec rake fix_newlines')
    end

    it 'allows committing a clean Ruby file in a spaced path and excluded specs_e2e files' do
      write_repo_file('sub dir/good_file.rb', "# frozen_string_literal: true\n\nputs 'ok'\n")
      write_repo_file('specs_e2e/rails_8/ignored.rb', 'unused = 1   ')
      run_git('add', 'sub dir/good_file.rb', 'specs_e2e/rails_8/ignored.rb')

      stdout, stderr, status = attempt_commit('test clean commit')

      expect(status).to be_success, stdout + stderr
    end
  end
end

# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'

require File.expand_path('../../rakelib/newline_checker', __dir__)

RSpec.describe NewlineChecker do
  around do |example|
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p('spec')
        example.run
      end
    end
  end

  def write_file(path, content = "content\n")
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, content)
  end

  describe '.text_files' do
    it 'includes dotfiles, dot-directories, and common extensionless text files' do
      write_file('Gemfile')
      write_file('Rakefile')
      write_file('Gemfile.lock')
      write_file('Dockerfile')
      write_file('.rubocop.yml')
      write_file('.rubocop_todo.yml')
      write_file('.github/workflows/lint.yml')
      write_file('lib/example.rb')

      expect(described_class.text_files).to include(
        'Gemfile',
        'Rakefile',
        'Gemfile.lock',
        'Dockerfile',
        '.rubocop.yml',
        '.rubocop_todo.yml',
        '.github/workflows/lint.yml',
        'lib/example.rb'
      )
    end

    # script/check-docs-sidebar and .agents/shaka/bin/* are bare-named executables:
    # they match no extension and no known basename, so a name-only rule left this
    # gem's own scripts unchecked by the very task that enforces trailing newlines.
    it 'includes extensionless scripts identified by their shebang' do
      write_file('script/check-docs-sidebar', "#!/usr/bin/env bash\necho ok\n")
      write_file('.agents/shaka/bin/validate', "#!/usr/bin/env bash\nexit 0\n")
      write_file('script/deploy', "#!/bin/sh\necho hi\n")

      expect(described_class.text_files).to include(
        'script/check-docs-sidebar',
        '.agents/shaka/bin/validate',
        'script/deploy'
      )
    end

    it 'excludes extensionless files that are not scripts' do
      write_file('LICENSE', "MIT\n")
      write_file('bin/notes', "just prose\n")

      expect(described_class.text_files).not_to include('LICENSE', 'bin/notes')
    end

    it 'excludes binary files even when their names match text globs' do
      write_file('config.yml', "\x00\x01binary")

      expect(described_class.text_files).not_to include('config.yml')
    end

    it 'excludes vendored, generated, and fixture trees' do
      write_file('specs_e2e/rails_6_1/config/app.yml')
      write_file('e2e/support/index.js')
      write_file('spec/fixtures/example.rb')

      expect(described_class.text_files).not_to include(
        'specs_e2e/rails_6_1/config/app.yml',
        'e2e/support/index.js',
        'spec/fixtures/example.rb'
      )
    end

    # Running specs_e2e/*/test.sh populates these two trees with tens of
    # thousands of files. They sit under the excluded specs_e2e/ prefix, so
    # traversal is pruned at specs_e2e/ and never descends into them.
    it 'excludes installed dependencies under an excluded tree' do
      write_file('specs_e2e/rails_6_1/test/node_modules/cypress/index.js')
      write_file('specs_e2e/rails_6_1/vendor/bundle/ruby/3.0.0/gems/rake/lib/rake.rb')

      expect(described_class.text_files).not_to include(
        'specs_e2e/rails_6_1/test/node_modules/cypress/index.js',
        'specs_e2e/rails_6_1/vendor/bundle/ruby/3.0.0/gems/rake/lib/rake.rb'
      )
    end
  end

  describe '.missing_final_newline?' do
    it 'is true when the last byte is not a newline' do
      write_file('a.rb', 'puts 1')

      expect(described_class.missing_final_newline?('a.rb')).to be(true)
    end

    it 'is false when the file ends with a newline' do
      write_file('a.rb', "puts 1\n")

      expect(described_class.missing_final_newline?('a.rb')).to be(false)
    end

    it 'is false for an empty file' do
      write_file('a.rb', '')

      expect(described_class.missing_final_newline?('a.rb')).to be(false)
    end
  end

  # Guards against the regression that prompted this rule: the checker must see
  # the repository's own bare-named scripts, including ones this gem ships.
  describe 'coverage of this repository' do
    it 'covers the repository\'s extensionless scripts' do
      Dir.chdir(File.expand_path('../..', __dir__)) do
        covered = described_class.text_files

        expect(covered).to include(
          'script/check-docs-sidebar',
          '.agents/shaka/bin/validate',
          '.agents/bin/lint'
        )
      end
    end
  end

  describe '.text_file?' do
    it 'accepts known extensions and basenames without opening the file' do
      expect(described_class.text_file?('lib/example.rb')).to be(true)
      expect(described_class.text_file?('Gemfile')).to be(true)
    end

    it 'treats dotfiles as extensioned so they are not treated as extensionless scripts' do
      expect(described_class.extensionless?('.gitignore')).to be(false)
      expect(described_class.extensionless?('script/check-docs-sidebar')).to be(true)
    end
  end

  describe '.missing_final_newline_files' do
    it 'flags in-scope files missing a trailing newline and skips valid or out-of-scope paths' do
      write_file('Gemfile', 'source "https://rubygems.org"')
      write_file('lib/ok.rb', "puts 1\n")
      write_file('.agents/shaka/bin/validate', "#!/usr/bin/env bash\nexit 0")
      write_file('LICENSE', 'MIT')
      write_file('image.png', "\x89PNG\x1A")
      write_file('specs_e2e/rails_6_1/config/no_newline.yml', 'key: value')

      result = described_class.missing_final_newline_files(
        [
          './Gemfile',
          'lib/ok.rb',
          '.agents/shaka/bin/validate',
          'LICENSE',
          'image.png',
          'specs_e2e/rails_6_1/config/no_newline.yml',
          'deleted_file.rb'
        ]
      )

      expect(result).to eq(['Gemfile', '.agents/shaka/bin/validate'])
    end

    it 'skips symlinks pointing to files missing a trailing newline' do
      write_file('target.rb', 'puts 1')
      File.symlink('target.rb', 'link.rb')

      expect(described_class.missing_final_newline_files(['link.rb'])).to eq([])
    end
  end
end

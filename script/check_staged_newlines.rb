#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative '../rakelib/newline_checker'

missing = NewlineChecker.missing_final_newline_files(ARGV)
exit 0 if missing.empty?

warn 'Files missing final newline:'
missing.each { |file| warn "  #{file}" }
warn "Run 'bundle exec rake fix_newlines' to fix."
exit 1

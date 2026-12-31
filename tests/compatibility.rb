# frozen_string_literal: true

class FuzCliTest
  def test_recoverable_configuration_preserves_json_across_cache_and_command_modes
    code = "Layout/TrailingWhitespace"
    active = "#{code}:\n  Enabled: true\n"
    write("dirty.rb", "x = 1  \ny = 2  \n")
    write("clean.rb", "x = 1\n")
    flags = ["--cache-root", File.join(File.realpath(@dir), "cache"), "--cache", "true", "-f", "json"]
    namespace = ".rubocop.yml: Warning: Style/TrailingWhitespace has the wrong namespace - replace it with #{code}\n"
    option = "Warning: #{code} does not support Bogus parameter.\n\nSupported parameters are:\n\n  - Enabled\n  - AllowInHeredoc\n"
    severity = "Warning: Invalid severity 'banana'. Valid severities are info, refactor, convention, warning, error, fatal.\n"
    [
      [active.sub("Layout", "Style"), namespace, "convention"],
      [active + "  Bogus: true\n  Severity: error\n", option, "error"],
      [active + "  Severity: banana\n", severity, "convention"]
    ].each do |yaml, warning, level|
      project_config(yaml)
      expected = invoke(1, "rubocop", *flags, "dirty.rb")
      assert_equal warning == severity ? warning * 2 : warning, expected.last
      offenses = JSON.parse(expected.first).fetch("files").first.fetch("offenses")
      assert_equal [[code, level, 1], [code, level, 2]],
                   offenses.map { |o| [o["cop_name"], o["severity"], o.dig("location", "line")] }
      assert_equal expected, invoke(1, *flags, "dirty.rb")
      _, trace = invoke(1, "rubocop", "--debug", *flags, "dirty.rb")
      assert_includes trace, "Cache hit: dirty.rb"
      assert_includes trace, expected.last
      clean = invoke(0, "rubocop", *flags, "clean.rb")
      assert_equal warning == severity ? "" : warning, clean.last
      invoke(2, "check", "--fix", "dirty.rb")
      assert_equal "x = 1  \ny = 2  \n", File.read(File.join(@dir, "dirty.rb"))
    end
    write("disabled.rb", "# rubocop:disable Layout/TrailingWhitespace\nx = 1  \ny = 2  \n# rubocop:enable Layout/TrailingWhitespace\n")
    2.times do
      out, err = invoke(0, "rubocop", *flags, "disabled.rb")
      assert_equal severity * 2, err
      assert_empty JSON.parse(out).fetch("files").first.fetch("offenses")
    end
    out, err = invoke(0, "rubocop", "-a", *flags, "dirty.rb")
    assert_equal severity * 2, err
    assert_equal 2, JSON.parse(out).dig("summary", "offense_count")
    assert_equal "x = 1\ny = 2\n", File.read(File.join(@dir, "dirty.rb"))
    write("dirty.rb", "x = 1  \ny = 2  \n")
    project_config(active)
    assert_empty invoke(1, "rubocop", *flags, "dirty.rb").last
  end

  def test_missing_inputs_never_report_uncommitted_corrections
    project_config("Layout/TrailingWhitespace:\n  Enabled: true\n")
    sources = { "first.rb" => "x = 1  \n", "edit.rb" => SAMPLE, "last.rb" => "y = 2  \n" }
    sources.each { |name, source| write(name, source) }
    names = sources.keys
    problem = "Error: No such file or directory: #{File.join(File.realpath(@dir), 'missing.rb')}\n"
    withheld = "changes withheld because the check was incomplete"
    [["-a"], ["-A"], ["-a", "--dry-run"], ["-a", "--diff"]].each do |mode|
      (0..names.length).each do |position|
        paths = names.dup.insert(position, "missing.rb")
        inspected = names.take(position)
        changed = inspected - ["edit.rb"]

        out, err = invoke(2, "rubocop", *mode, "-f", "json", *paths)
        assert_equal problem, err
        report = JSON.parse(out)
        assert_equal inspected, report.fetch("files").map { |file| file.fetch("path") }
        report.fetch("files").each do |file|
          offenses = file.fetch("offenses")
          refute offenses.any? { |offense| offense.fetch("corrected") }
          code = file.fetch("path") == "edit.rb" ? COP : "CorrectionError"
          assert_equal [code], offenses.map { |offense| offense.fetch("cop_name") }
        end
        assert_equal({ "offense_count" => position, "target_file_count" => names.length + 1,
                       "inspected_file_count" => position }, report.fetch("summary"))

        %w[progress simple clang].each do |format|
          out, err = invoke(2, "rubocop", *mode, "-f", format, *paths)
          assert_equal problem, err
          refute_match(/corrected/i, out)
          assert_equal changed.length, out.scan(withheld).length
          assert_match(/^#{position} files? inspected, /, out)
        end

        invoke(2, "rubocop", *mode, "-f", "json", "-o", "report.json", *paths)
        refute_path_exists File.join(@dir, "report.json")
        sources.each { |name, source| assert_equal source, File.binread(File.join(@dir, name)) }
      end
    end
  end

  def test_inherited_renames_are_resolved_before_autocorrect
    write("edit.rb", "x = 1  \n")
    %w[TrailingWhitespace Style/TrailingWhitespace].each do |name|
      write("base.yml", "#{name}:\n  Enabled: true\n")
      project_config("inherit_from: base.yml\nLayout:\n  Enabled: false\n")
      out, err = invoke(0, "rubocop", "-a", "-f", "json", "edit.rb")
      assert_includes err, "base.yml: Warning:"
      assert_empty JSON.parse(out).fetch("files").first.fetch("offenses")
      assert_equal "x = 1  \n", File.read(File.join(@dir, "edit.rb"))
    end
  end

  def test_inherited_exclusions_merge_after_normalizing_the_parent_name
    files = %w[legacy.rb vendor.rb example.rb]
    files.each { |file| write(file, "p :ok  \n") }
    code = "Layout/TrailingWhitespace"
    %w[TrailingWhitespace Style/TrailingWhitespace Layout/TrailingWhitespace].each do |parent|
      write("base.yml", "#{parent}:\n  Enabled: true\n  Exclude: ['legacy.rb']\n")
      [code, "Style/TrailingWhitespace"].each do |child|
        project_config(<<~YAML)
          inherit_from: base.yml
          inherit_mode:
            merge: [Exclude]
          #{child}:
            Enabled: true
            Exclude: ['vendor.rb']
        YAML
        out, err = invoke(1, "rubocop", "--cache", "false", "-f", "json", *files)
        results = JSON.parse(out).fetch("files")
        assert_equal(child == code ? %w[example.rb] : %w[legacy.rb example.rb],
                     results.filter_map { |file| file.fetch("path") if file.fetch("offenses").any? })
        assert_equal [parent, child].count { |name| name != code }, err.scan("Warning:").length
      end
    end
  end

  def test_unrecoverable_configuration_cannot_write_even_when_another_cop_can_fix
    write("edit.rb", "x = 1  \n")
    ["Imaginary/Unknown:\n  Enabled: true\n", "Style/IfUnlessModifier:\n  Enabled: banana\n",
     "plugins: [unknown-plugin]\n", "Style/IfUnlessModifier:\n  Exclude: [\n"].each do |yaml|
      project_config("Layout/TrailingWhitespace:\n  Enabled: true\n" + yaml)
      invoke(2, "rubocop", "-a", "edit.rb")
      assert_equal "x = 1  \n", File.read(File.join(@dir, "edit.rb"))
    end
  end

  def test_merged_correction_reports_deduplicate_suppressed_offenses_by_exact_position
    project_config(%w[Style/FrozenStringLiteralComment Layout/EmptyLineAfterMagicComment
                      Layout/SpaceAfterComma Lint/RedundantCopDisableDirective
                      Lint/RedundantCopEnableDirective].map { |cop| "#{cop}:\n  Enabled: true\n" }.join)
    region = "# rubocop:disable Layout/SpaceAfterComma\np [1,2]\n# rubocop:enable Layout/SpaceAfterComma\n"
    write("edit.rb", region + "p [3,4]\n")
    report = JSON.parse(invoke(0, "rubocop", "-A", "-f", "json", "edit.rb").first)
    assert_equal "# frozen_string_literal: true\n\np [1, 2]\np [3, 4]\n", File.read(File.join(@dir, "edit.rb"))
    assert_equal 6, report.dig("summary", "offense_count")
    write("edit.rb", region + "p [33,4]\n")
    invoke(0, "rubocop", "-A", "-f", "json", "edit.rb")
    assert_equal "# frozen_string_literal: true\n\n#{region}p [33, 4]\n", File.read(File.join(@dir, "edit.rb"))
  end

  def test_explicit_directive_policy_cannot_disable_itself
    code = "Style/DisableCopsWithinSourceCodeDirective"
    project_config("#{code}:\n  Enabled: true\n")
    %W[all Style #{code}].each do |target|
      write("policy.rb", "run # rubocop:disable #{target}\n")
      rows = JSON.parse(invoke(1, "check", "-f", "json", "--only", code, "policy.rb").first)
      assert_equal [[code, 1, 5]], rows["diagnostics"].map { |d| [d["code"], *d["start"].values_at("line", "column")] }
    end
  end

  def test_config_disabled_cops_can_be_enabled_for_a_statement_or_region
    project_config
    write("edit.rb", <<~'RUBY')
      before = "skip"
      # rubocop:enable-next Style/StringLiterals
      once = "one"
      after = "skip"
      # rubocop:push +Style/StringLiterals
      inside = "two"
      # rubocop:pop
      outside = "skip"
      # rubocop:enable Style/StringLiterals
      again = "three"
      # rubocop:disable Style/StringLiterals
      done = "skip"
    RUBY
    args = %w[check --format json edit.rb]
    rows = JSON.parse(invoke(1, *args).first).fetch("diagnostics")
    assert_equal [3, 6, 10], rows.map { |row| row.dig("start", "line") }
    assert_equal ["Style/StringLiterals"], rows.map { |row| row["code"] }.uniq
    assert_empty JSON.parse(invoke(0, *args, "--except", "Style/StringLiterals").first)["diagnostics"]
    assert_empty JSON.parse(invoke(0, *args, "--only", COP).first)["diagnostics"]
    assert_empty JSON.parse(invoke(0, *args, "--ignore-disable-comments").first)["diagnostics"]
    invoke(0, *args, "--fix")
    actual = File.read(File.join(@dir, "edit.rb"))
    assert_equal %w[one two three], actual.scan(/'(\w+)'/).flatten
    assert_equal 4, actual.scan('"skip"').length
    invoke(0, *args)
  end

  def test_redundant_directive_splices_only_unused_known_cops
    project_config(<<~YAML)
      Lint/RedundantCopDisableDirective:
        Enabled: true
      Lint/EmptyExpression:
        Enabled: true
      Lint/EmptyEnsure:
        Enabled: true
    YAML
    write("edit.rb", "{ a: 1, a: 2 } # rubocop:disable Lint/EmptyExpression, #{COP}, Lint/EmptyEnsure -- keep\n")
    args = %w[check --format json edit.rb]
    before = JSON.parse(invoke(1, *args).first)
    assert_equal [UNUSED, UNUSED], before.fetch("diagnostics").map { |row| row.fetch("code") }
    invoke(0, *args, "--fix")
    assert_equal "{ a: 1, a: 2 } # rubocop:disable #{COP} -- keep\n", File.read(File.join(@dir, "edit.rb"))
    source = "{ a: 1, a: 2 } # rubocop:disable #{COP}, Custom/PrivateCheck\n"
    write("edit.rb", source)
    invoke(1, *args, "--fix")
    assert_equal source, File.read(File.join(@dir, "edit.rb"))
    write("edit.rb", "x # rubocop:disable Lint/EmptyExpression\n")
    invoke(0, *args, "--except", "Lint/EmptyExpression")
  end

  def test_nested_heredoc_preserves_interpolation_locations_and_rejects_partial_edits
    source = <<~'RUBY'
      result = <<~OUTER
        #{translate(<<~INNER)}
          #{ { timeout: 5, timeout: 30 } }
        INNER
      OUTER
    RUBY
    write("edit.rb", source)
    row = check_json(1, "edit.rb").fetch("diagnostics").fetch(0)
    assert_equal COP, row.fetch("code")
    assert_equal 3, row.dig("start", "line")
    assert_equal source.lines[2].rindex("timeout") + 1, row.dig("start", "column")
    partial = source.sub("  INNER\n", "")
    write("edit.rb", partial)
    assert_equal false, check_json(2, "--fix", "edit.rb")["complete"]
    assert_equal partial, File.read(File.join(@dir, "edit.rb"))
  end

  def test_rails_schema_lookup_starts_in_the_app_for_inherited_and_external_configs
    FileUtils.mkdir_p(File.join(@dir, "web/app/models"))
    FileUtils.mkdir_p(File.join(@dir, "web/db"))
    FileUtils.mkdir_p(File.join(@dir, "shared"))
    write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n")
    write("shared/config.yml", "AllCops:\n  TargetRubyVersion: 3.4\n")
    write("web/app/models/user.rb", <<~RUBY)
      class User < ApplicationRecord
        self.ignored_columns = [:legacy]
        validates :email, uniqueness: true
      end
    RUBY
    write("web/db/schema.rb", "create_table :users do |t|\n  t.string 'email'\nend\n")
    codes = %w[Rails/UnusedIgnoredColumns Rails/UniqueValidationWithoutIndex]
    inspect_app = lambda do |*flags|
      out, err, status = Open3.capture3({ "PATH" => "" }, @exe, "check", "--no-cache",
                                       "--only", codes.join(","), "-f", "json", *flags,
                                       "app/models/user.rb", chdir: File.join(@dir, "web"), unsetenv_others: true)
      assert_equal 1, status.exitstatus, "#{out}\n#{err}"
      assert_equal codes, JSON.parse(out).fetch("diagnostics").map { |row| row.fetch("code") }
    end
    inspect_app.call
    inspect_app.call("--config", "../shared/config.yml")
    FileUtils.mkdir_p(File.join(@dir, "db"))
    write("db/schema.rb", "create_table :users do |t|\n  t.string 'legacy'\nend\n")
    inspect_app.call
  end

  def test_rails_schema_lookup_only_falls_back_when_missing
    FileUtils.mkdir_p(File.join(@dir, "db"))
    FileUtils.mkdir_p(File.join(@dir, "web/app/models"))
    write("db/schema.rb", "create_table :users do |t|\n  t.string 'email'\nend\n")
    write("web/.rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n")
    write("web/app/models/user.rb", "class User < ApplicationRecord\n  validates :email, uniqueness: true\nend\n")
    code = "Rails/UniqueValidationWithoutIndex"
    args = ["check", "--only", code, "-f", "json", "web/app/models/user.rb"]
    assert_equal code, JSON.parse(invoke(1, *args).first).dig("diagnostics", 0, "code")

    write("web/db", "not a directory")
    assert_equal code, JSON.parse(invoke(1, *args).first).dig("diagnostics", 0, "code")
    File.delete(File.join(@dir, "web/db"))

    # An inaccessible local schema must not silently reuse the parent's cached result.
    File.symlink("db", File.join(@dir, "web/db"))
    error = invoke(2, *args).first
    assert_includes error, "web/db/schema.rb"
    assert_includes error, "cannot inspect Rails database schema"
  end

  def test_parallel_models_use_their_own_project_schema
    ignored = "Rails/UnusedIgnoredColumns"
    unique = "Rails/UniqueValidationWithoutIndex"
    paths = []
    %w[first second missing].each do |project|
      FileUtils.mkdir_p(File.join(@dir, project, "app/models"))
      FileUtils.mkdir_p(File.join(@dir, project, "db"))
      write("#{project}/.rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n")
      schema = +""
      %w[user post].each do |model|
        path = "#{project}/app/models/#{model}.rb"
        paths << path
        write(path, <<~RUBY)
          class #{model.capitalize} < ApplicationRecord
            self.ignored_columns = [:legacy]
            validates :email, uniqueness: true
          end
        RUBY
        schema << "create_table '#{model}s' do |t|\n  t.string 'email'\n"
        schema << "  t.string 'legacy'\n" if project == "first"
        schema << "end\n"
        schema << "add_index :#{model}s, :email, unique: true\n" if project == "second"
      end
      write("#{project}/db/schema.rb", schema) unless project == "missing"
    end
    args = ["--only", "#{ignored},#{unique}", "-f", "json", "--no-cache", *paths]
    serial = invoke(1, "check", "--no-parallel", *args)
    assert_equal serial, invoke(1, "check", "--parallel", *args)
    findings = JSON.parse(serial.first).fetch("files").to_h do |file|
      [file.fetch("path"), file.fetch("offenses").map { |row| row.fetch("cop_name") }]
    end
    assert_equal paths, findings.keys
    assert_equal [[unique], [unique], [ignored], [ignored], [], []], findings.values

    write("second/db/schema.rb", "create_table :users do |t|\n")
    assert_includes invoke(2, "check", "--parallel", *args).first, "second/db/schema.rb"
  end

  def test_rails_schema_invalidates_the_model_cache_without_executing_ruby
    FileUtils.mkdir_p(File.join(@dir, "app/models"))
    FileUtils.mkdir_p(File.join(@dir, "db"))
    write("app/models/user.rb", "class User < ApplicationRecord\n  validates :email, uniqueness: true\nend\n")
    schema = <<~'RUBY'
      File.write("touched", "never")
      ActiveRecord::Schema[7.1].define(version: 1) do
        create_table "users" do |t|
          t.string "email"
        end
      end
    RUBY
    write("db/schema.rb", schema)
    cop = "Rails/UniqueValidationWithoutIndex"
    args = ["check", "--debug", "--cache-root", "cache", "--only", cop, "-f", "json", "app/models/user.rb"]
    first, log = invoke(1, *args)
    assert_includes log, "Cache miss"
    assert_equal cop, JSON.parse(first).dig("diagnostics", 0, "code")
    assert_includes invoke(1, *args).last, "Cache hit"
    write("db/schema.rb", schema.sub('t.string "email"', "t.string \"email\"\n    t.index [\"email\"], unique: true"))
    assert_includes invoke(0, *args).last, "Cache miss"
    assert_includes invoke(0, *args).last, "Cache hit"
    write("db/schema.rb", "create_table :users do |t|\n")
    assert_includes invoke(2, *args).first, "db/schema.rb"
    invoke(0, *args, "--isolated")
    refute_path_exists File.join(@dir, "touched")
  end

  def test_rails_adapter_precedence_and_isolation
    FileUtils.mkdir_p(File.join(@dir, "db/migrate"))
    FileUtils.mkdir_p(File.join(@dir, "config"))
    path = "db/migrate/20231018000001_add_bio.rb"
    write(path, "add_column :users, :bio, :text, null: false\n")
    write("config/database.yml", "base: &base\n  adapter: mysql2\ndevelopment:\n  <<: *base\n")
    args = ["check", "--only", "Rails/NotNullColumn", "-f", "json", path]
    invoke(0, *args)
    invoke(1, *args, "--isolated")
    write(".rubocop.yml", "plugins: [rubocop-rails]\nRails/NotNullColumn:\n  Database: postgresql\n")
    invoke(1, *args)
  end
end

class FuzCliTest
  def test_rubocop_optional_listing_arguments_and_option_errors
    project_config
    assert_equal invoke(0, "--show-docs-url", COP),
                 invoke(0, "--show-docs-url", "Layout", "--show-docs-url=#{COP}")
    assert_equal "invalid argument: --fail-level=bad\nFor usage information, use --help\n",
                 invoke(2, "rubocop", "--fail-level=bad").last
    assert_equal "--cache-root cannot be used with --cache false\n",
                 invoke(2, "rubocop", "-Cfalse", "--cache-root", "cache").last
  end

  def test_rubocop_defaults_precedence_and_native_isolation
    project_config
    write(".rubocop", "--only 'Layout/LineLength'\n--format json\n")
    file_default, = invoke(0, "rubocop", "edit.rb")
    assert_empty JSON.parse(file_default).fetch("files").first.fetch("offenses")
    env = { "PATH" => "", "RUBOCOP_OPTS" => "--only '#{COP}'" }
    out, err, status = Open3.capture3(env, @exe, "edit.rb", chdir: @dir, unsetenv_others: true)
    assert_equal 1, status.exitstatus, err
    assert_equal COP, JSON.parse(out).dig("files", 0, "offenses", 0, "cop_name")
    out, err, status = Open3.capture3(env, @exe, "rubocop", "--only", "Layout/TrailingWhitespace",
                                     "edit.rb", chdir: @dir, unsetenv_others: true)
    assert_equal 0, status.exitstatus, err
    assert_empty JSON.parse(out).dig("files", 0, "offenses")
    assert_equal COP, check_json(1, "edit.rb").dig("diagnostics", 0, "code")
  end

  def test_implicit_options_cannot_modify_sources_or_start_services
    project_config
    before = File.binread(File.join(@dir, "edit.rb"))
    %w[-a -A -Pa -x -oother.json --out=other.json --mcp --init --regenerate-todo].each do |word|
      write(".rubocop", "#{word}\n")
      stdout, stderr = invoke(2, "rubocop", "edit.rb")
      assert_empty stdout
      assert_includes stderr, ".rubocop"
      refute File.exist?(File.join(@dir, "other.json"))
      assert_equal before, File.binread(File.join(@dir, "edit.rb"))
    end
    write(".rubocop", "--only 'unclosed")
    assert_includes invoke(2, "rubocop", "edit.rb").last, "Malformed"
    assert_equal COP, check_json(1, "edit.rb").dig("diagnostics", 0, "code")
    invoke(1, "rubocop", "--isolated", "--only", COP, "edit.rb")
  end

  def test_invalid_selector_reports_targets_without_claiming_inspection
    project_config
    write("other.rb", "1\n")
    out, err = invoke(2, "rubocop", "-fj", "--only", "Unknown/MatrixCop", "edit.rb", "other.rb")
    assert_equal "Unrecognized cop or department: Unknown/MatrixCop.\n", err
    data = JSON.parse(out)
    assert_empty data.fetch("files")
    assert_equal({ "offense_count" => 0, "target_file_count" => 2, "inspected_file_count" => 0 },
                 data.fetch("summary"))
    assert_equal false, check_json(2, "--only", "Unknown/MatrixCop", "edit.rb").fetch("complete")
  end

  def test_pending_warnings_go_to_stderr_once_and_follow_department_versions
    write(".rubocop.yml", "AllCops:\n  NewCops: disable\nGemspec:\n  NewCops: '1.65.0'\n")
    write("other.rb", "true\n")
    args = ["rubocop", "--only", COP, "-fjson", "edit.rb", "other.rb"]
    out, err = invoke(1, *args)
    assert_equal 2, JSON.parse(out).dig("summary", "inspected_file_count")
    assert_equal 1, err.scan("Gemspec/AttributeAssignment: # new in 1.77").length
    refute_includes err, "Gemspec/AddRuntimeDependency"
    refute_includes err, "Layout/"
    assert_empty invoke(1, *args, "--disable-pending-cops").last
    assert_empty invoke(1, *args, "--enable-pending-cops").last
    assert_empty invoke(1, "check", "--only", COP, "edit.rb").last
  end
end

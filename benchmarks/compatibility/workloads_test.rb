# frozen_string_literal: true

require "minitest/autorun"
require_relative "workload_report"

class WorkloadsTest < Minitest::Test
  class Fixture < Workload
    attr_accessor :fault
    attr_reader :calls

    def capture(env, args, mode)
      raise "Debug changes message prefixes" unless args.include?("--display-cop-names")
      cache = env.fetch("XDG_CACHE_HOME")
      raise "Unresolved cache path" unless File.realdirpath(cache) == cache
      hit = File.directory?("#{cache}/fuz")
      (@calls ||= []) << [mode, args.first, hit]
      FileUtils.mkdir_p("#{cache}/fuz/v1")
      File.write("#{cache}/fuz/v1/results-1.json", "{}")
      raw = JSON.generate(files: [{ path: "a.rb", offenses: [] }],
                          summary: { inspected_file_count: 1, offense_count: 0 })
      raw += " " if args.first == "head" && @fault == mode
      trace = "Cache #{hit && @fault != :miss ? 'hit' : 'miss'}: a.rb\n"
      sample = mode == :memory ? { peak_group_footprint_bytes: 2**20 } : 10
      [raw, mode == :trace ? trace : "", Struct.new(:exitstatus).new(0), sample]
    end
  end

  def projects
    Dir.mktmpdir do |tmp|
      root = File.join(tmp, "alias")
      File.symlink(tmp, root)
      install = lambda do |_, _, dir, pins:|
        File.write(File.join(dir, "a.rb"), "")
        ["a.rb"]
      end
      RepositorySources.stub(:install, install) do
        yield RepositorySources::WORKLOADS.keys.to_h { |name| [name, Fixture.new(root, "", name, base: "base", head: "head")] }
      end
    end
  end

  def test_gate_precedes_every_measurement
    projects do |suite|
      suite.fetch("gitlab").fault = :verify
      assert_raises(RuntimeError) { Workload.run(suite, 20) }
      suite.each_value { |p| refute p.calls.any? { |mode, *| %i[timing memory].include?(mode) } }
    end
  end

  def test_cache_and_sample_drift
    %i[miss timing memory].each do |fault|
      projects do |suite|
        suite.fetch("rack").fault = fault
        assert_raises(RuntimeError) { Workload.run(suite, 20) }
      end
    end
  end

  def test_report
    projects do |suite|
      result = Workload.run(suite, 20)
      calls = suite.fetch("rack").calls.select { |mode, *| mode == :timing }
      assert_equal %w[base head head base], calls.first(4).map { |call| call[1] }
      assert_equal [false] * 40 + [true] * 40, calls.map(&:last)
      data = JSON.parse(JSON.generate(projects: result, runs: 20, memory_runs: 4,
                                      config: RepositorySources::CONFIG, args: Workload::ARGS,
                                      order: (1..20).map { |r| Measurement.order(%w[base head], r) }))
      table = WorkloadReport.render(data)
      assert_equal 8, table.lines.size
      assert_includes table, "| gitlab | 6882 | 0 | warm |"
      assert_equal [3, 1.5], WorkloadReport.stats([1, 2, 4, 9], 4)
      data["projects"]["rack"]["cold"]["ms"]["base"].pop
      assert_raises(RuntimeError) { WorkloadReport.render(data) }
    end
  end
end

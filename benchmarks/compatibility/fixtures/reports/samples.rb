# frozen_string_literal: true

module ReportSamples
  def read(name)
    JSON.parse(File.read(File.join(__dir__, "#{name}.json")))
  end

  def memory_samples(tool)
    [2, 1, 4, 3].map do |size|
      { "samples" => 5, "max_processes" => %w[rubocop ruby_wc].include?(tool) ? 3 : 1,
        "peak_process_rss_bytes" => size * 1024**2, "peak_group_footprint_bytes" => size * 2 * 1024**2 }
    end
  end
end

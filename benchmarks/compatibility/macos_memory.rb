# frozen_string_literal: true

# Development only. Run separately from wall-clock trials. /usr/bin/time
# reports the largest individual RSS high-water mark, even for forked tools.
# Also sample the concurrent footprint of an isolated process group so
# parallel workers count together without adding unrelated lifetime peaks.
require "open3"
require "tempfile"

class MacOSMemory
  INTERVAL = 0.005
  MAX_PIDS = 256

  def initialize
    raise "Memory measurement requires macOS" unless RUBY_PLATFORM.include?("darwin")

    require "fiddle"
    int, ptr = Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP
    lib = Fiddle::Handle::DEFAULT
    @members = Fiddle::Function.new(lib["proc_listpgrppids"], [int, ptr, int], int)
    @usage = Fiddle::Function.new(lib["proc_pid_rusage"], [int, int, ptr], int)
    @pids = "\0" * (4 * MAX_PIDS)
    # Darwin sys/resource.h, rusage_info_v0: UUID, then ten uint64_t
    # fields. ri_phys_footprint is the eighth, in bytes.
    @info = "\0" * (16 + 10 * 8)
  end

  def sample(group)
    count = @members.call(group, @pids, @pids.bytesize)
    raise "Cannot enumerate benchmark process group" unless (0...MAX_PIDS).cover?(count)

    workers = 0
    footprint = @pids.unpack("i#{count}").sum do |pid|
      next 0 if pid == group # Exclude /usr/bin/time itself.
      if @usage.call(pid, 0, @info) != 0
        next 0 if Fiddle.last_error == Errno::ESRCH::Errno # Exited since enumeration.

        raise SystemCallError.new("proc_pid_rusage", Fiddle.last_error)
      end
      workers += 1
      @info.unpack1("Q", offset: 16 + 7 * 8)
    end
    [workers, footprint]
  end

  def track(wait)
    peak = workers = samples = 0
    loop do
      count, bytes = sample(wait.pid)
      workers = count if count > workers
      peak = bytes if bytes > peak
      samples += 1 if count.positive?
      break if wait.join(INTERVAL)
    end
    raise "No process footprint measured" unless peak.positive?

    { peak_group_footprint_bytes: peak, max_processes: workers, samples: samples }
  end

  def capture(env, command, dir, input)
    Tempfile.create("fuz-time-") do |stats|
      cmd = ["/usr/bin/time", "-l", "-o", stats.path, *command]
      Open3.popen3(env, *cmd, chdir: dir, pgroup: true) do |stdin, stdout, stderr, wait|
        out = Thread.new { stdout.read }
        err = Thread.new { stderr.read }
        writer = Thread.new { stdin.write(input); stdin.close }
        memory = track(wait)
        writer.value
        status = wait.value
        counters = File.read(stats.path)
        rss = Integer(counters[/^\s*(\d+)\s+maximum resident set size$/, 1])
        raise "No peak RSS" unless rss.positive?

        [out.value, err.value, status, memory.merge(peak_process_rss_bytes: rss)]
      end
    end
  end
end

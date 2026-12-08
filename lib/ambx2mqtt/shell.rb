module Ambx2mqtt
  # Runs a command that must finish by a deadline, and returns what it printed.
  # A command still running at the deadline, or interrupted while waited on, is
  # stopped and reaped before the call ends. Errors never repeat the output.
  class Shell
    class TimedOut < StandardError; end
    class Failed < StandardError; end

    def output_of(*command, within:)
      Thread.handle_interrupt(Object => :never) do
        run(command, within)
      end
    end

    private

    def run(command, within)
      input, output, waiter = Open3.popen2(*command)
      input.close
      reader = drain(output)
      wait_for(reader, waiter, command.first, within)
    ensure
      clean_up(waiter, reader, output)
    end

    def drain(output)
      Thread.new { output.read }.tap { |reader| reader.report_on_exception = false }
    end

    def wait_for(reader, waiter, name, within)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + within
      Thread.handle_interrupt(Object => :immediate) do
        [ reader, waiter ].each do |thread|
          left = [ deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0 ].max
          raise TimedOut, "#{name} was still running after #{within} seconds" unless thread.join(left)
        end
      end
      finished(reader.value, waiter.value, name)
    end

    def finished(output, status, name)
      raise Failed, "#{name} failed: #{status}" unless status.success?

      output
    end

    def clean_up(waiter, reader, output)
      stop(waiter)
      waiter&.join
      reader&.kill
      reader&.join
      output&.close
    end

    def stop(waiter)
      Process.kill(:KILL, waiter.pid) if waiter&.alive?
    rescue Errno::ESRCH
      nil
    end
  end
end

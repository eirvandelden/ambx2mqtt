require "test_helper"
require "tmpdir"

class ShellTest < Minitest::Test
  DEADLINE = 2
  GENEROUS = 10

  def setup
    @shell = Ambx2mqtt::Shell.new
    @pids = []
    @directory = Dir.mktmpdir
  end

  def teardown
    @pids&.each { |pid| stop(pid) }
    FileUtils.remove_entry(@directory) if @directory
  end

  def test_a_command_still_running_at_its_deadline_is_given_up
    elapsed = timed do
      assert_raises(Ambx2mqtt::Shell::TimedOut) { @shell.output_of("sleep", "30", within: DEADLINE) }
    end

    assert_operator elapsed, :<, GENEROUS
  end

  def test_a_command_gives_back_what_it_printed
    assert_equal "hunter2", @shell.output_of("sh", "-c", "printf hunter2", within: GENEROUS)
  end

  def test_a_command_that_prints_more_than_a_pipe_holds_still_finishes
    output = @shell.output_of("sh", "-c", "head -c 1000000 /dev/zero", within: GENEROUS)

    assert_equal 1_000_000, output.bytesize
  end

  def test_a_command_that_fails_does_not_repeat_what_it_printed
    error = assert_raises(Ambx2mqtt::Shell::Failed) do
      @shell.output_of("sh", "-c", "printf hunter2; exit 1", within: GENEROUS)
    end

    refute_includes error.message, "hunter2"
  end

  def test_a_command_given_up_on_after_printing_does_not_repeat_it
    error = assert_raises(Ambx2mqtt::Shell::TimedOut) do
      @shell.output_of("sh", "-c", "printf hunter2; exec sleep 30", within: DEADLINE)
    end

    refute_includes error.message, "hunter2"
  end

  def test_a_command_that_closes_its_output_and_keeps_running_is_given_up
    elapsed = timed do
      assert_raises(Ambx2mqtt::Shell::TimedOut) do
        @shell.output_of("sh", "-c", "exec >&-; exec sleep 30", within: DEADLINE)
      end
    end

    assert_operator elapsed, :<, GENEROUS
  end

  def test_a_command_that_finishes_is_reaped
    @shell.output_of("sh", "-c", "echo $$ > \"$1\"", "sh", pid_file, within: GENEROUS)

    assert_gone read_pid
  end

  def test_a_command_that_fails_is_reaped
    assert_raises(Ambx2mqtt::Shell::Failed) do
      @shell.output_of("sh", "-c", "echo $$ > \"$1\"; exit 1", "sh", pid_file, within: GENEROUS)
    end

    assert_gone read_pid
  end

  def test_a_command_given_up_on_is_stopped_and_reaped
    assert_raises(Ambx2mqtt::Shell::TimedOut) do
      @shell.output_of("sh", "-c", "echo $$ > \"$1\"; exec sleep 30", "sh", pid_file, within: DEADLINE)
    end

    assert_gone read_pid
  end

  def test_a_command_is_stopped_when_an_interrupt_arrives
    assert_stopped_when_interrupted(Interrupt.new)
  end

  def test_a_command_is_stopped_when_the_service_is_told_to_stop
    assert_stopped_when_interrupted(SignalException.new("TERM"))
  end

  def test_the_stand_in_takes_the_same_arguments_as_the_shell
    assert_equal Ambx2mqtt::Shell.instance_method(:output_of).parameters,
      StandInShell.instance_method(:output_of).parameters
  end

  private

  def assert_stopped_when_interrupted(interruption)
    reading = Thread.new do
      @shell.output_of("sh", "-c", "echo $$ > \"$1\"; exec sleep 30", "sh", pid_file, within: 30)
    end
    reading.report_on_exception = false
    wait_for_pid_file

    reading.raise(interruption)

    raised = assert_raises(interruption.class) { reading.join }
    assert_same interruption, raised
    assert_gone read_pid
  end

  def pid_file
    File.join(@directory, "pid")
  end

  def wait_for_pid_file
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + GENEROUS
    sleep 0.05 until (File.size?(pid_file) && File.read(pid_file).end_with?("\n")) ||
      Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
  end

  def read_pid
    flunk "the command never wrote its pid" unless File.size?(pid_file)

    Integer(File.read(pid_file)).tap { |pid| @pids << pid }
  end

  def assert_gone(pid)
    assert_raises(Errno::ESRCH, "process #{pid} is still there") { Process.kill(0, pid) }
    assert_raises(Errno::ECHILD, "process #{pid} was not reaped") { Process.wait(pid) }
  end

  def stop(pid)
    Process.kill(:KILL, pid)
  rescue Errno::ESRCH
    nil
  end

  def timed
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  end
end

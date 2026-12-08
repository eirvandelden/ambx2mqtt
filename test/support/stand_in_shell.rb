# Stands in for Shell, recording the command and deadline it was given and
# acting out how the command ended.
class StandInShell
  attr_reader :ran, :within

  def initialize(output = "", success: true, times_out: false)
    @output = output
    @success = success
    @times_out = times_out
  end

  def output_of(*command, within:)
    @ran = command
    @within = within
    raise Ambx2mqtt::Shell::TimedOut, "stand-in ran out of time" if @times_out
    raise Ambx2mqtt::Shell::Failed, "stand-in failed" unless @success

    @output
  end
end

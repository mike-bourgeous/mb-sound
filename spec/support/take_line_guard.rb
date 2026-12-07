# Examples that leave a take's console line open on their thread.
# Take#begin_line puts [take, line] in the thread's Session context until
# Take#end_line (Session.set_context_fields: it doesn't follow a block, so
# no with_context restores it).  Changes made on that thread afterwards
# are journaled with the open line's id.  Take line ids counted from 1 in
# every take then, so a later example's take claimed them: debug_methods_spec
# left line 2 of its take open, and tempo_changes_spec's take then counted
# a tempo set before it began as its own (3 :tempo entries for 2), in any
# process that ran the two files in that order.  Line ids are unique in the
# process since fixes-25, but changes still go to whatever line is open.
#
# This guard closes a line left open after every example and fails the
# example that left it (call `take.end_line`, in an `after` block when the
# line is opened in `before`; Take#line closes its own).
module TakeLineGuard
  class << self
    # Closes the console line left open on this thread, if any, and
    # returns what it was ("line 2 (\"debug_dump\")"), else nil.
    def close_open_line
      _take, line = MB::Sound::Session.context&.take_line
      return nil unless line
      MB::Sound::Session.set_context_fields(take_line: nil)
      "line #{line.id} (#{line.code.to_s.lines.first.to_s.strip[0, 60].inspect})"
    end
  end
end

RSpec.configure do |config|
  config.after(:each) do
    left = TakeLineGuard.close_open_line
    next unless left
    raise "the example left a take's console #{left} open on this thread, so later changes would be journaled as that line's: " \
          'call take.end_line (spec/support/take_line_guard.rb)'
  end
end

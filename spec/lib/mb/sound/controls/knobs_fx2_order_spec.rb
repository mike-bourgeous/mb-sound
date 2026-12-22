# Knobs fix round 2, build knob order (his hardware test of live knobs M4,
# note 9): the inspector's and the surface's order of a track's settings
# stays as it was across a build knob's rebuilds.  The init voice's sync
# and wave2 swapped places (and so faders 4 and 5) at each rebuild: while
# on, Tone#param_info kept sync where the sync pulses' node sat, second;
# while off, it was added last.  Offline Sessions.
RSpec.describe('knobs fix round 2: settings keep their order across rebuilds', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                               channels: 1, master_gain: 1, realtime: false, buffer_size: 800, raise_errors: true)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  def run(s, code, frames: 3200)
    MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }.tap { render(s, frames) }
  end

  def render(s, frames) = (frames / 800).times { s.process_buffer(800) }

  # True if library instrument +name+ has build knobs, after checking that
  # its settings keep their order in the inspector and on the surface's
  # pages as each turns across its range and back; false for one without,
  # or a preset that isn't a melodic instrument (an effect, a set, a kit).
  def keeps_order?(name)
    s = session
    begin
      run(s, "track :t, seq(C4).n4.loop, :#{name}; bg :t")
    rescue StandardError
      return false
    end
    knobs = s.arrangement.build_knobs_of(:t)
    return false if knobs.empty?

    side = MB::Sound::Surface::SessionSide.new(s)
    gatherer = MB::Sound::UI::Inspect::Gatherer.new
    order = -> {
      rows = gatherer.call(s, { track: :t }).nodes.map { |nd| [nd.label, nd.entries.map(&:label)] }
      [rows, side.sections(:t).transform_values { |l| l.map(&:label) }]
    }
    before = order.()
    knobs.each do |kn|
      k = s.knob_named(kn)
      was = k.value
      [k.range.end, k.range.begin, was].each do |to|
        run(s, "turn #{kn.inspect}, #{to}, on: :now", frames: 1600)
        expect(k.value).to eq(to.to_f), "#{name}: #{kn} didn't land at #{to}"
        expect(order.()).to eq(before), "#{name}: #{kn} at #{to}"
      end
    end
    true
  end

  it 'keeps the order of the init voice\'s settings across its sync\'s rebuilds' do
    expect(keeps_order?('init')).to eq(true)
  end

  # (the sweep: every library preset)
  it 'keeps the order of every library instrument\'s settings across its build knobs\' rebuilds', :slow do
    names = Dir[File.join(MB::Sound::GraphIO.library_presets_dir, '*.mbg.rb')].map { |f| File.basename(f, '.mbg.rb') }.sort
    checked = names.select { |n| keeps_order?(n) }
    expect(checked).to include('init', 'square_pluck', 'plain_strings')
  end
end

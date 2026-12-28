require_relative '../../../../support/surface_rehearsal'

# A short session at a BCF2000 and a KRONOS, step by step as a player types
# and moves it, both units pretended (spec/support/surface_rehearsal.rb):
# the attack where the hands expect it, the page menu, cables under a held
# chord, a drum played, a send and a link, a snapshot, a bus's and the
# master's faders, a loaded set's.  The lines are typed as they stand here.
RSpec.describe 'a session at the control surface', :aggregate_failures, render_budget: { seconds: 240, reason: 'plays a set as the hands and the console change it' } do
  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    allow(MB::Sound).to receive(:attach_live_midi).and_return(nil)
    allow(MB::Sound).to receive(:attach_session_midi).and_return(nil)
    @gain = MB::Sound::Session.monitor_gain
    @r = SurfaceRehearsal.new
    @r.type "track :lead, seq(C3, E3, G3, E3).n8.loop, L.inst.acid"
    @r.kronos
    @r.type "arm :lead, input: 'mioXL Korg KRONOS'"
    @r.type 'design :lead'
  end

  after do
    @r.close
    MB::Sound::Session.monitor_gain = @gain
  end

  attr_reader :r

  # The columns' knobs without their track.
  def bare(list, track = :lead) = list.map { |k| k&.to_s&.delete_prefix("#{track}/") }

  def show(key)
    r.tap(key)
    r.run(1)
  end

  # The position of a knob (0..1).
  def position(name) = r.knob(name).spec.position(r.value(name)).to_f

  it 'has the attack on fader 5 and slider 5 in one instrument after another, and undo brings the first back as it was left' do
    show(:page3)
    expect(r.title).to eq('DESIGN  AMP ENV 1/2 (lead)')
    expect(r.labels.last(4)).to eq(%w[attack decay sustain release])
    expect(r.sliders).to eq(r.columns)
    r.fader(5, 0.7)
    expect(position(:'lead/env/attack')).to be_within(0.01).of(0.7)
    r.slider(5, 0.4)
    expect(position(:'lead/env/attack')).to be_within(0.01).of(0.4)
    expect(r.at(5)).to be_within(0.01).of(0.4) # (the motor follows the slider)
    r.slider(6, 0.3)
    left = r.values.slice(:'lead/env/attack', :'lead/env/decay')

    r.type 'track :lead, L.inst.house_bass', 2.6
    expect(r.labels.last(4)).to eq(%w[attack decay sustain release])
    expect(r.sliders).to eq(r.columns)
    r.type 'undo', 2.6
    expect(r.values.slice(*left.keys)).to eq(left)
    expect(r.sliders).to eq(r.columns)
    r.type 'track :lead, :init', 2.6
    expect(bare(r.columns).last(4)).to eq(%w[attack decay sustain release])
    expect(r.sliders).to eq(r.columns)
  end

  it 'opens a menu of pages while a page key is held, has eight columns, and the listening level under SHIFT' do
    r.type 'track :lead, :init', 2.6
    r.run(1)
    expect(r.title).to start_with('DESIGN  SOURCE 1/2')
    r.menu(:page1, :upper2)
    r.run(1)
    expect([r.title, bare(r.columns).first(3)]).to eq(['DESIGN  SOURCE 2/2 (lead)', %w[glide osc1/phase osc2/phase]])
    show(:page1) # (the lit key: the next page)
    expect(r.title).to start_with('DESIGN  SOURCE 1/2')

    names = r.columns
    expect(bare(names)[4]).to eq('sync')
    r.fader(5, 0.8)
    r.bar
    expect(r.value(:'lead/sync')).to eq(1)
    expect(r.columns).to eq(names)
    r.fader(5, 0.1)
    r.bar
    expect(r.value(:'lead/sync')).to eq(0)

    r.fader(8, 0.6)
    expect(position(:'lead/am')).to be_within(0.01).of(0.6)
    r.press(:user4)
    r.fader(8, 0.4, wait: 0.2)
    r.release(:user4)
    expect(MB::Sound::Session.monitor_gain).to be < 0.5
    r.run(2.5)
    expect(position(:'lead/am')).to be_within(0.01).of(0.6)
    expect(r.at(8)).to be_within(0.01).of(0.6)
  end

  it 'keeps a chord sounding and its columns in place while cables come and go' do
    r.type 'track :lead, :init', 2.6
    show(:page2)
    names = r.columns
    r.midi([60, 64, 67].map { |n| [0.01, [0x90, n, 90]] }, wait: 0.5)
    level = r.run(0.5)
    expect(level).to be > 0.01
    ['wire :"lead/cutoff", :velocity, 2.oct', 'wire :"lead/filter/drive", :aftertouch, 4', 'wire :"lead/filter/drive", :aftertouch, 16',
     'undo', 'undo', 'redo!', 'redo!', 'wire :"lead/decay", :velocity, 0.5', 'unwire :"lead/decay/velocity"'].each do |line|
      r.type line, 0.1
      expect(r.run(0.2)).to be_between(level / 4, level * 4), "after #{line}"
      expect(r.columns).to eq(names), "after #{line}"
    end
    expect(r.misturned).to eq([])
    r.midi([60, 64, 67].map { |n| [0.01, [0x80, n, 0]] })
  end

  it 'brings the drum that was played to the faders and the sliders' do
    r.type "track :drums, grid(kick: 'x...', snare: '..x.').loop, L.kit.tr808"
    r.type "arm :drums, input: 'mioXL Korg KRONOS'"
    r.type 'design :drums', 1.5
    expect(bare(r.columns, :drums).first(3)).to eq(%w[kick/tune kick/decay kick/level])
    { 38 => 'snare', 49 => 'cymbal', 36 => 'kick' }.each do |note, drum|
      r.run(2)
      r.note(note, hold: 0.1)
      r.run(1)
      expect(bare(r.columns, :drums)[1..2]).to eq(["#{drum}/decay", "#{drum}/level"])
      expect(r.sliders).to eq(r.columns)
      r.slider(2, 0.8)
      expect(position(:"drums/#{drum}/decay")).to be_within(0.01).of(0.8)
    end
    r.menu(:page1, :upper2)
    r.run(1)
    expect(bare(r.columns, :drums)[1]).to eq('snare/decay')
    expect(r.misturned).to eq([])
  end

  it 'puts a send on the master slider, and one fader on two linked cutoffs' do
    r.type 'track :pad, seq(C3, G3).n1.loop, L.inst.dnb_pad; level :pad, -12.db; bg :pad', 0.5
    r.type 'bus(:verb) { |s| s.reverb(:hall, mix: 1) }', 2.6
    r.type 'feed :lead, :verb, -12.db'
    show(:page2)
    names = r.columns
    r.type 'learn :"lead>verb"'
    r.kronos_move({ master_slider: 0.7 })
    expect(position(:'lead>verb')).to be_within(0.01).of(0.7)
    expect([r.columns, r.sliders]).to eq([names, names])

    r.type 'link :"lead/cutoff", :"pad/cutoff"'
    r.fader(1, 0.6)
    expect(position(:'lead/cutoff')).to be_within(0.01).of(0.6)
    expect(r.value(:'pad/cutoff')).to eq(r.value(:'lead/cutoff'))
    r.type 'design :pad', 1.5
    show(:page2)
    expect(bare(r.columns, :pad)[0]).to eq('cutoff')
    r.fader(1, 0.3) # (turned by itself, it leaves the link)
    expect(r.value(:'pad/cutoff')).not_to eq(r.value(:'lead/cutoff'))
    r.type 'undo', 0.5
    expect(r.value(:'pad/cutoff')).to eq(r.value(:'lead/cutoff'))
  end

  it 'remembers a moment, and the motors go back to it' do
    show(:page2)
    was = [1, 2].to_h { |n| [n, r.at(n)] }
    r.type 'snap :a'
    r.faders({ 1 => 0.9, 2 => 0.7 })
    r.type 'recall :a, over: 1', 5
    was.each { |n, at| expect(r.at(n)).to be_within(0.01).of(at) }
  end

  # (surface-columns-1: on a sound with an effect of its own, the delay's wet
  # and longest time left the page once its two written numbers were knobs; a
  # stereo sound, dnb_pad, had no such page)
  %w[funk_choir bamboo_flute dnb_pad].each do |name|
    it "keeps a delay's four columns in `fx` as they are turned one by one: #{name}" do
      r.type "track :lead, L.inst.#{name}", 2.6
      r.type 'fx :lead, ->(s) { s.delay(0.2, feedback: 0.3) }', 2.6
      _, i, j = r.pages.find { |t, *| t == 'TRACK FX' }
      r.page!(i, j)
      was = r.columns
      expect(was.compact.length).to eq(4)
      (1..4).each do |n|
        r.fader(n, 0.3 + 0.1 * n)
        r.bar
        expect(r.columns).to eq(was), "after fader #{n}: #{r.columns.inspect}, before #{was.inspect}"
        expect(position(was[n - 1])).to be_within(0.02).of(0.3 + 0.1 * n)
      end
      r.type 'undo', 2.6
      expect(r.columns).to eq(was)
    end
  end

  it 'has a filter in `fx` on the faders of a stereo sound' do
    r.type 'track :lead, L.inst.dnb_pad', 2.6
    r.type 'fx :lead, ->(s) { s.lp4(800, resonance: 0.3) }', 2.6
    _, i, j = r.pages.find { |t, *| t == 'TRACK FX' }
    r.page!(i, j)
    expect(bare(r.columns).compact).to eq(%w[fx/cutoff fx/resonance])
    r.fader(1, 0.4)
    r.bar
    expect(position(r.columns[0])).to be_within(0.02).of(0.4)
    expect(bare(r.columns).compact).to eq(%w[fx/cutoff fx/resonance])
  end

  # (what its code leaves out can't be a knob: the page had a wet and a
  # longest time that left at the first touch)
  # His line, 2026-12-27: `bg L.gen.blur_line` (a player without a name: 1)
  # with the unit on said "surface: NoMethodError: undefined method 'to_sym'
  # for an instance of Integer", and `clear_set` said it again.
  %i[design perform mix].each do |focus|
    it "has every control moved in #{focus.to_s.upcase} beside a player without a name, and says no error" do
      r.type 'disarm :lead; clear_set'
      r.kronos
      r.here { r.mapper.focus = focus unless r.mapper.focus.name == focus }
      keys = r.model.controls.values.select { |c| c.kind == :button }.map(&:id) - %i[lower8]
      ['bg L.gen.blur_line', 'bg C3.saw.lp4(500).at(-20.db)'].each do |line|
        r.type line, 2.5
        keys.each do |k|
          r.tap(k)
          r.here { r.mapper.focus = focus unless r.mapper.focus.name == focus }
        end
        r.faders((1..7).to_h { |n| [n, 0.6] }, wait: 0.6)
        (1..7).each { |n| r.here { r.model.input(:"encoder#{n}", :value, 0.6) } }
        r.sliders
        r.run(0.6)
        r.type 'clear_set', 1.0
      end
      expect(r.said.grep(/Error|to_sym/)).to eq([])
      expect(r.said.grep(/has no name/).any?).to be(focus == :design)
    end
  end

  it "offers none of the numbers inside a rack in `fx`" do
    r.type 'track :lead, :init; fx :lead, (rack(:echo, in: :audio) { |sig| sig.delay(0.2, feedback: 0.3) })', 2.6
    expect(r.pages.map(&:first)).not_to include('TRACK FX')
    r.type 'track :lead, L.inst.dnb_pad', 2.6
    expect(r.pages.map(&:first)).not_to include('TRACK FX')
  end

  it "has a bus's effects and the master's on the faders, the KRONOS staying with the track it plays" do
    r.type 'bus(:verb) { |s| s.reverb(:hall, mix: 1) }', 2.6
    r.type 'feed :lead, :verb, -12.db'
    show(:page2)
    held = r.sliders
    r.type 'design :verb', 1.5
    expect(bare(r.columns, :verb).first(2)).to eq(%w[reverb/decay reverb/mix])
    was = r.value(:'verb/reverb/decay')
    at = r.at(1)
    r.fader(1, 0.3)
    expect(position(:'verb/reverb/decay')).to be_within(0.01).of(0.3)
    r.type 'undo', 2
    expect(r.value(:'verb/reverb/decay')).to eq(was)
    expect(r.at(1)).to be_within(0.01).of(at)

    r.type 'master { |m| m.hp1(30).softclip(0.5, 0.95) }', 2.6
    r.type 'design :master', 1.5
    expect(bare(r.columns, :master)[0]).to eq('hp1/cutoff')
    r.fader(1, 0.4)
    expect(position(:'master/hp1/cutoff')).to be_within(0.01).of(0.4)
    expect(r.sliders).to eq(held)
  end

  it "has a loaded set's knobs on the columns they had, the motors where they were left" do
    allow(MB::Sound::GraphIO).to receive(:presets_dir).and_return(tmp_path('presets'))
    show(:page2)
    r.fader(1, 0.6)
    places = r.places
    r.type 'save :surface_try, set', 0.5
    r.close
    @r = SurfaceRehearsal.new
    r.kronos
    r.type 'preset :surface_try', 1
    r.type 'design :lead', 2.6
    show(:page2)
    expect(r.places).to eq(places)
    expect(r.at(1)).to be_within(0.01).of(0.6)
    expect(r.misturned).to eq([])
  ensure
    MB::Sound::Library.reload!
  end
end

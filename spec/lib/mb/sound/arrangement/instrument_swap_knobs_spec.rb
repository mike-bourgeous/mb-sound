# Knobs fix round 3 (his second hardware test, 2026-12-20, notes 7-8,
# cause O): after an instrument swap the track kept knobs the new patch
# doesn't read: the init voice's build knob `sync` (counted as read
# because some earlier build of the track had read it) and the live
# cables' amounts (kept while their knob was, though that knob was dropped
# in the same swap), so the KRONOS sliders were shifted by one.  His
# order, offline, the KRONOS following :lead.
RSpec.describe('an instrument swap drops the old patch\'s knobs', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
  end

  after do
    MB::Sound::UI::Design.close if defined?(MB::Sound::UI::Design)
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                               master_gain: 1, realtime: false, buffer_size: 512, raise_errors: true)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  def run(s, code)
    MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }.tap { 40.times { s.process_buffer } }
  end

  # The track's own knobs, in the order they were made.
  def panel(s) = s.controls.instance_variable_get(:@finder).send(:declared, :lead)

  def sliders(s, n) = (1..n).map { |i| s.controls.send(:slot_target, s.controls.devices['K'], s.controls.devices['K'].profile.control(:"slider#{i}")) }

  it 'keeps only the new patch\'s knobs on the panel, in his order, and undo brings the old ones back' do
    s = session
    run(s, 'design :lead')
    run(s, "wire :'lead/cutoff', :velocity, 2.oct")
    run(s, "wire :'lead/filter/drive', :aftertouch, 4")
    run(s, "unwire :'lead/cutoff/velocity'")
    run(s, 'undo')
    run(s, "wire :'lead/filter/drive', :aftertouch, 16")
    s.controls.device('K', profile: MB::Sound::Controls::Profile.kronos, follow: :lead)
    before = panel(s)
    expect(before).to include(:"lead/sync", :"lead/cutoff/velocity.amount", :"lead/filter/drive/aftertouch[1].amount")

    run(s, 'track :lead, L.inst.jungle_keys')
    expect(panel(s)).to eq(before) # (the init voice is heard until its bar)
    180.times { s.process_buffer } # (it plays: past the launch point)
    expect(panel(s)).to eq([:"lead/decay"])
    # (the sliders: ENV, attack to release of the second envelope and the amp's)
    keys = %i[sine[1]/phase_mod/env/attack sine[1]/phase_mod/env/decay sine[1]/phase_mod/env/sustain sine[1]/phase_mod/env/release amp_env/attack decay amp_env/sustain amp_env/release].map { |k| :"lead/#{k}" }
    expect(sliders(s, 8).values_at(0, 1, 2, 3, 5, 6, 7)).to eq(keys.values_at(0, 1, 2, 3, 5, 6, 7)) # (slider 5 is silent on the unit)
    # (its own highpass is lead/filter too, without the init voice's drive)
    expect(s.knobs.keys.grep(/\Alead\/(sync|cutoff|filter\/(drive|resonance|mode))/)).to eq([])

    run(s, 'design :lead')
    expect(panel(s)).to eq([:"lead/decay"])

    run(s, 'track :lead, L.inst.acid')
    180.times { s.process_buffer }
    expect(panel(s)).to eq([:"lead/cutoff", :"lead/env_mod", :"lead/glide", :"lead/drive"])
    expect(sliders(s, 4)).to eq(%i[lead/diode/cutoff/acid_env/attack lead/diode/cutoff/acid_env/decay lead/diode/cutoff/acid_env/sustain lead/diode/cutoff/acid_env/release])

    # (the swaps are undo steps; the same knobs, in their order)
    run(s, 'undo')
    180.times { s.process_buffer }
    expect(panel(s)).to eq([:"lead/decay"])
    run(s, 'undo')
    180.times { s.process_buffer }
    expect(panel(s)).to eq(before)
  end

  it 'keeps a build knob and a cable the new instrument reads (the init voice again)' do
    s = session
    run(s, 'design :lead')
    run(s, "wire :'lead/cutoff', :velocity, 2.oct")
    run(s, 'track :lead, L.inst.init')
    expect(panel(s)).to include(:"lead/sync", :"lead/cutoff", :"lead/cutoff/velocity.amount")
    expect(s.knob_named(:'lead/cutoff').cables.map(&:name)).to eq([:velocity])
  end
end

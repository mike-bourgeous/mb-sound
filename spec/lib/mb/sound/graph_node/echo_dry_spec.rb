# A delay with feedback: or mix: is an echo and plays the note it repeats, as
# ping_pong and tape_echo do (the maintainer, 2026-12-26: "Delay was originally
# a pure primitive with no mix or feedback, but now that it's a full effect,
# dry on by default makes sense"); one without is the sound, later.
RSpec.describe('#delay, when it plays the dry sound (carols-answers-1)', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true).tap { |s| sessions << s }
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  def heard(s, seconds) = Array.new((seconds * 60).round) { s.process_buffer.map(&:dup) }.transpose.map { |c| Numo::DFloat.hstack(c) }

  # (without the time it was saved at)
  def saved(s) = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }.sub(/saved: "[^"]*", /, "")

  # A session with set +text+ loaded.
  def loaded(text) = session.tap { |s| MB::Sound::Session.with_context(session: s) { io.load(text) } }

  # What `sig.CALL` makes of a saw, 6000 samples of each channel.
  def played(call, stereo: false)
    sig = MB::Sound.module_eval(stereo ? 'stereo(330.hz.saw.at(0.1), 220.hz.saw.at(0.1))' : '330.hz.saw.at(0.1)')
    out = sig.instance_eval(call)
    outs = out.is_a?(MB::Sound::GraphNode::Channels) ? out.outputs : [out]
    Array.new(12) { outs.map { |o| o.sample(500).dup.not_inplace! } }.transpose.map { |c| Numo::SFloat.hstack(c) }
  end

  it 'plays the note and its echoes with feedback: or mix:, by the words and law of ping_pong' do
    {
      'delay(0.02, feedback: 0.5)' => 'delay(0.02, feedback: 0.5, dry: 1)',
      'delay(1.n64, feedback: -6.db)' => 'delay(1.n64, feedback: -6.db, dry: 1, wet: 1)',
      'delay(0.02, feedback: 0.5, wet: 0.3)' => 'delay(0.02, feedback: 0.5, dry: 1, wet: 0.3)',
      'delay(0.02, feedback: 0.4.constant)' => 'delay(0.02, feedback: 0.4.constant, dry: 1)',
      'delay(0.02, feedback: 0)' => 'delay(0.02, feedback: 0, dry: 1)', # (a knob saved at 0 keeps the note)
      'delay(0.02, feedback: 0.5, mix: 0.3)' => 'delay(0.02, feedback: 0.5, dry: 0.7 ** 0.5, wet: 0.3 ** 0.5)',
      'delay(0.02, mix: 0)' => 'itself',
      'delay(0.02, feedback: 0.5) { |d| d.lp1(900) }' => 'delay(0.02, feedback: 0.5, dry: 1) { |d| d.lp1(900) }',
      'delay(0.02, feedback: 0.5) { |d| d.wet { |w| w.lp1(900) } }' => 'delay(0.02, feedback: 0.5, dry: 1) { |d| d.wet { |w| w.lp1(900) } }',
      'feedback_delay(0.02, feedback: 0.5) { |d| d.lp1(900) }' => 'feedback_delay(0.02, feedback: 0.5, dry: 1) { |d| d.lp1(900) }',
    }.each { |call, said| expect(played(call)).to eq(played(said)), call }
    wide = 'delay(MB::Sound.channels(0.02, 0.03), feedback: MB::Sound.channels(0.5, 0.2))'
    expect(played(wide, stereo: true)).to eq(played(wide.sub(/\)\z/, ', dry: 1)'), stereo: true))

    # (the first note comes at once, as loud as ping_pong's)
    note, echo, pong = ['itself', 'delay(0.02, feedback: 0.5)', 'ping_pong(0.02, feedback: 0.5)'].map { |c| played(c)[0][0...900] }
    expect(echo).to eq(note)
    expect(pong).to eq(note)
  end

  it 'is the sound alone, later, without them' do
    dry = played('itself')[0]
    ['delay(100.samples)', 'delay(100.samples, wet: 1)', 'delay(100.samples, feedback: nil)', 'delay(100.samples, feedback: false)', 'delay(100.samples, feedback: 0, dry: 0)'].each do |call|
      x = played(call)[0]
      expect(x[0...100].abs.max).to eq(0), call
      expect(x[100..]).to eq(dry[0...-100]), call
    end
    expect(played('delay(100.samples, wet: 0.5)')[0][0...100].abs.max).to eq(0)
    expect(played('delay(0.02, feedback: 0.5, dry: 0)')[0][0...900].abs.max).to eq(0)
  end

  it 'saves what its knobs were turned to' do
    s = session
    run(s, 'track(:a, seq(A3).n4.loop) { |c| c.tone.saw.at(0.1).delay(0.05, feedback: 0.4) }; track(:b, seq(A3).n4.loop) { |c| c.tone.saw.at(0.1).delay(0.05) }; bg :a; bg :b')
    heard(s, 0.1)
    expect(s.knobs[:'a/delay/dry'].latest_value).to eq(1)
    run(s, 'turn :"a/delay/dry", 0; turn :"b/delay/wet", 0.5')
    heard(s, 0.2)
    [false, true].each do |defined|
      run(s, 'update! :a; update! :b') if defined
      again = loaded(saved(s))
      run(again, 'bg :a; bg :b')
      heard(again, 0.1)
      expect(%w[a/delay/dry b/delay/wet b/delay/dry].map { |k| again.knobs[k.to_sym].latest_value }).to eq([0, 0.5, 0]), saved(s)
    end
  end
end

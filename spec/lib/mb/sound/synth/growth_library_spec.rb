# The number of voices turned (Synth::Growth) over the library's instruments:
# the voices that join are the same as those the sound was built with, so no
# number changes its name with the count, and a save brings it all back.
RSpec.describe(MB::Sound::Synth::Growth, 'over the library') do
  after { MB::Sound.rewind }

  def quietly
    out, err = $stdout, $stderr
    $stdout = $stderr = StringIO.new
    yield
  ensure
    $stdout, $stderr = out, err
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  # What a save of +s+ doesn't bring back.
  def lost(s)
    left = {}
    path = MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.save(tmp_path('grown.mbg.rb'), s.arrangement, left_out: left) }
    held = JSON.parse(JSON.generate(MB::Sound::Session::Holdings.of(s, without: left.keys)))
    # (a range made around the number the code has)
    MB::Sound::GraphIO::ReadBack.findings(path, held).map(&:to_s).grep_v(/'s (from|to) comes back/)
  end

  # What is wrong with instrument +head+ once its count is turned, or nil: [[what, details], ...].
  def faults(head)
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2)
    run(s, "track :lead, #{head}, seq(C3, E3, C2, G2).n8.loop\nbg :lead")
    4.times { s.process_buffer }
    return nil unless s.knob_named(:'lead/synth/voices')

    @grown += 1
    names = s.knobs.keys.sort
    run(s, 'turn :"lead/synth/voices", 12')
    4.times { s.process_buffer }
    bad = []
    now = s.knobs.keys.sort
    bad << ['names', (now - names).first(3), (names - now).first(3)] unless now == names

    # (each voice reads the knobs the first one does)
    y = MB::Sound::Session::Carry.graph_nodes(s.ui_graphs.fetch(:lead).instance_variable_get(:@nodes)).grep(MB::Sound::Synth).find { |x| x.voices == 12 }
    reads = y.voice_list.map { |v| v.graph.grep(MB::Sound::GraphNode::Knob::Reader).map { |r| r.knob.name.to_s }.tally }
    odd = reads.index { |r| r != reads[0] }
    bad << ["voice #{odd + 1} reads", (reads[odd].to_a - reads[0].to_a).first(3), (reads[0].to_a - reads[odd].to_a).first(3)] if odd
    l = lost(s)
    bad << ['a save', l.first(3)] unless l.empty?

    # (then numbers turned, and a cable each voice has for itself)
    rng = Random.new(head.sum)
    cut = names.find { |n| n.to_s.end_with?('lp4/cutoff') }
    (run(s, "wire #{cut.inspect}, :velocity, 0.5.oct") rescue ArgumentError) if cut
    names.each do |n|
      k = s.knob_named(n)
      spec = s.sound_spec(k) || k.spec
      next if rng.rand < 0.5 || spec.choices? || n == :'lead/synth/voices'
      run(s, "turn #{n.inspect}, #{spec.scale.value(rng.rand)}, smooth: 0")
    rescue ArgumentError
      next # (a number that takes no turn while it plays)
    end
    4.times { s.process_buffer }
    l = lost(s)
    bad << ['a save with numbers turned', l.first(3)] unless l.empty?
    [head, *bad] unless bad.empty?
  ensure
    s&.close
  end

  def sweep(heads)
    was = MB::Sound.live?
    MB::Sound.live = true
    @grown = 0
    heads.filter_map { |h| quietly { faults(h) } }
  ensure
    MB::Sound.live = was
  end

  # (one whose synth is built inside another call: its voice block noted no
  # calls as the sound was built, and did when it ran again, so an
  # oscillator's level had another name in the new voices; the harpsichord's
  # mix, named as its voices are adopted, had with a first fix of that)
  it 'keeps the names of the numbers in a sound built inside a call, in every voice and through a save' do
    expect(sweep(%w[L.inst.sq80_vox_lead L.inst.harpsichord L.inst.neon_poly])).to eq([])
    expect(@grown).to eq(3)
  end

  it 'keeps them in every instrument with several voices', :slow, render_budget: { seconds: 900, reason: 'every instrument, saved and loaded twice' } do
    heads = MB::Sound::Library.index.entries(kind: :instrument).map { |e| e.head_path.to_s }.uniq
    expect(sweep(heads)).to eq([])
    expect(@grown).to be > 90
  end
end

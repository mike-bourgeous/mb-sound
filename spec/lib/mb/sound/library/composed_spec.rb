# DSL node methods on library effects (fx-entries-1; the maintainer's pick
# of 2026-12-09, "Chain on entries", after a console take tried
# `fx :drums, l.fx.room_smash.limit.limit`): an effect or master entry
# given a DSL method is a new effect, the entry's effect followed by the
# method, wherever an effect goes, printed and saved as written.
RSpec.describe(MB::Sound::Library::Composed, :aggregate_failures) do
  # The library's heads, and a riff for tracks
  def l = MB::Sound::L
  def keys = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4, MB::Sound::G4).n8.loop

  before { @sessions = [] }
  after {
    @sessions.each(&:close)
    MB::Sound.rewind
  }

  # +buffers+ buffers of what +make+ builds on a 220 Hz saw, built under
  # one seed (effects with random parts draw the same).
  def render(make, buffers: 2)
    g = MB::Sound.with_seed(11) { make.call(MB::Sound::Tone.new(frequency: 220).saw) }
    outs = g.respond_to?(:outputs) ? g.outputs : [g]
    SpecBuffers.join(Array.new(buffers) { outs.map { |o| o.sample(800).dup }.reduce(:+) })
  end

  # A Session that runs +setup+, then plays +buffers+ buffers; returns
  # [session, left channel].
  def run(setup, buffers: 40)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) { setup.call(s) }
    buffers.times { s.process_buffer }
    [s, Numo::DFloat.cast(out.captured[0])]
  end

  it 'makes a new frozen effect from an effect or master entry, leaving the entry as it was' do
    smash = l.fx.room_smash
    c = smash.limit
    expect(c).to be_a(described_class)
    expect(c).to be_frozen
    expect(c.entry).to equal(smash)
    expect(smash).to be_frozen
    expect(smash.respond_to?(:steps)).to eq(false)
    expect(c.kind).to eq(:effect)
    expect(c.to_ruby).to eq('L.fx.room_smash.limit')
    expect(c.inspect).to eq('#<Library::Composed L.fx.room_smash.limit>')

    # Chains of chains, arguments printed as Ruby, aliases under their official names
    cc = smash.limiter(ceiling: -1.db).lp4(3000.hz, resonance: 0.3).limit
    expect(cc.to_ruby).to eq('L.fx.room_smash.limit(ceiling: -1.db).lp4(3000.hz, resonance: 0.3).limit')
    expect(cc.steps.map(&:name)).to eq(%i[limit lp4 limit])
    expect(c.limit).not_to equal(c)
    expect(c.to_ruby).to eq('L.fx.room_smash.limit')
    expect(smash.limit).to eq(c)
    expect(smash.limit(ceiling: -2.db)).not_to eq(c)

    # A mastering entry composes too, into an effect
    m = l.master.club.limit
    expect([m.kind, m.to_ruby]).to eq([:effect, 'L.master.club.limit'])
  end

  it 'plays exactly like the effect followed by the method, through call, then, and to_proc' do
    smash = l.fx.room_smash
    ref = render(->(sig) { smash.(sig).limit(ceiling: -3.db) })
    expect(ref.abs.max).to be > 0.01
    expect(render(->(sig) { smash.limit(ceiling: -3.db).(sig) })).to eq(ref)
    expect(render(->(sig) { sig.then(&smash.limit(ceiling: -3.db)) })).to eq(ref)
    expect(render(->(sig) { smash.limit(ceiling: -3.db)[sig] })).to eq(ref)
    expect(render(->(sig) { smash.(sig).limit.limit })).to eq(render(->(sig) { smash.limit.limit.(sig) }))

    # (a graph built with it prints the calls it made, and rebuilds the same)
    g = MB::Sound::Tone.new(frequency: 220).saw.then(&l.fx.hall.lp4(3000))
    expect(g.to_ruby).to include('reverb(:hall).lp4(3000)')
  end

  it 'plays on a track as the list form does, saves as written, and loads back' do
    composed = l.fx.room_smash.limit(ceiling: -2.db)
    _, ref = run(->(_s) { MB::Sound.track(:keys, :funk_keys, fx: [l.fx.room_smash, -> { it.limit(ceiling: -2.db) }]); MB::Sound.bg(:keys, keys) })
    s, got = run(->(_s) { MB::Sound.track(:keys, :funk_keys, fx: composed); MB::Sound.bg(:keys, keys) })
    expect(got).to eq(ref)
    expect(ref.abs.max).to be > 0.01
    expect(s.arrangement.tracks[:keys].fx).to eq([composed])
    expect(MB::Sound::Arrangement::Fx.label(s.arrangement.tracks[:keys].fx)).to eq('L.fx.room_smash.limit(ceiling: -2.db)')

    # `fx` swaps it in, in a list too, and the set document prints it as written
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.track(:pad, :funk_keys, fx: [:juno1, l.fx.hall.lp4(2000)])
      s.master(l.fx.room_smash.compress(ratio: 4).limit)
    }
    s.process_buffer
    text = MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO::SetWriter.new(s.arrangement).to_s }
    expect(text).to start_with("# mb-sound set document").and include("graph #{MB::Sound::GraphIO::FORMAT}, kind: :set")
    expect(MB::Sound::GraphIO::FORMAT).to be >= 23
    expect(text).to include("track :keys, keys, :funk_keys, fx: L.fx.room_smash.limit(ceiling: -2.db)\n")
    expect(text).to include("track :pad, :funk_keys, fx: [:juno1, L.fx.hall.lp4(2000)]\n")
    expect(text).to include("master L.fx.room_smash.compress(ratio: 4).limit\n")

    s2 = MB::Sound::Session.new(realtime: false)
    @sessions << s2
    MB::Sound::Session.with_context(session: s2) { MB::Sound::GraphIO.load(text, session: s2) }
    expect(s2.arrangement.tracks[:keys].fx).to eq([composed])
    expect(s2.arrangement.tracks[:pad].fx).to eq([l.fx.chorus.juno1, l.fx.hall.lp4(2000)])
    expect(s2.master_block.effect).to eq(l.fx.room_smash.compress(ratio: 4).limit)
    s2.process_buffer
    text2 = MB::Sound::Session.with_context(session: s2) { MB::Sound::GraphIO::SetWriter.new(s2.arrangement).to_s }
    expect(text2.sub(/saved: "[^"]*"/, '')).to eq(text.sub(/saved: "[^"]*"/, ''))
  end

  it 'plays on the master as the block form does' do
    _, ref = run(->(s) { MB::Sound.track(:keys, :funk_keys); MB::Sound.bg(:keys, keys); s.master { |mix| l.fx.room_smash.(mix).limit(ceiling: -6.db) } })
    s, got = run(->(s) { MB::Sound.track(:keys, :funk_keys); MB::Sound.bg(:keys, keys); s.master(l.fx.room_smash.limit(ceiling: -6.db)) })
    expect(got).to eq(ref)
    expect(ref.abs.max).to be > 0.01
    expect(s.master_info).to eq('master: L.fx.room_smash.limit(ceiling: -6.db)')
  end

  it 'refuses blocks and nodes, naming the list and graph forms' do
    expect { l.fx.hall.delay(0.1) { _1 } }.to raise_error(ArgumentError, /L.fx.hall.delay takes no block on a library effect: fx :track, \[L.fx.hall, ->\{ it.delay\(0.1\) \{ ... \} \}\]/)
    expect { l.fx.hall.lp4(0.5.hz.lfo.at(300..3000)) }.to raise_error(
      ArgumentError, /L.fx.hall.lp4: a library effect's settings are plain values.*fx :track, \[L.fx.hall, ->\{ it.lp4\(...\) \}\], or in a graph: sig.then\(&L.fx.hall\).lp4\(...\)/
    )
    expect { l.fx.hall.limit.call }.to raise_error(ArgumentError, /L.fx.hall.limit takes the signal first/)
    expect(l.inst.dnb_reese.respond_to?(:limit)).to eq(false)
    expect(l.fx.hall.respond_to?(:limit)).to eq(true)
    expect(l.fx.hall.respond_to?(:feedback)).to eq(false)
    expect(MB::Sound::Library::Heads.completions('L.fx.hall.limit.lp')).to eq(['L.fx.hall.limit.lp1', 'L.fx.hall.limit.lp4'])
  end

  # The sweep (the brief's): every library effect and master entry chained
  # with one method plays as the entry followed by the method, and every
  # one prints as Ruby that a set document loads back to the same effect.
  it 'composes every effect and master entry with a method, playing and loading back the same' do
    entries = MB::Sound::Library.index.entries(kind: :effect) + MB::Sound::Library.index.entries(kind: :master)
    expect(entries.length).to be > 40
    failures = []
    plays = [] # (the composed effects that build on a plain signal)
    # (in a Session of its own: rack entries define their racks there)
    sweep = MB::Sound::Session.new(realtime: false)
    @sessions << sweep
    outcome = ->(&b) do
      b.call
    rescue StandardError => e
      "#{e.class}: #{e.message}"
    end
    MB::Sound::Session.with_context(session: sweep) {
      entries.each { |entry|
        c = entry.lp1(5000)
        # (an entry that needs more than a signal, as master :match needs a
        # reference, raises the same either way)
        want = outcome.() { render(->(sig) { entry.(sig).lp1(5000) }, buffers: 1) }
        got = outcome.() { render(->(sig) { c.(sig) }, buffers: 1) }
        failures << "#{c.to_ruby}: #{got.is_a?(String) || want.is_a?(String) ? [want, got].inspect[0, 200] : (got - want).abs.max}" unless got == want
        plays << c unless want.is_a?(String)
      }
    }
    expect(failures).to eq([])
    expect(plays.length).to be > 40

    # (a track's insert is built with its patch when the set loads, so the
    # chain holds the effects that play on a plain signal: master :match
    # needs a reference; take-channel-counts-1)
    text = "graph #{MB::Sound::GraphIO::FORMAT}, kind: :set\n\ntrack :t, :funk_keys, fx: [#{plays.map(&:to_ruby).join(', ')}]\n"
    s = MB::Sound::Session.new(realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(text, session: s) }
    expect(s.arrangement.tracks[:t].fx).to eq(plays)
  end
end

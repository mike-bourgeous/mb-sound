# A line whose notes a transform made to overlap is one note in one voice, and
# dies away where the envelope falls to nothing: the console says so once (the
# maintainer, 2026-12-27, of `.echo` on one voice).
RSpec.describe(MB::Sound::Arrangement::SlurHint, :aggregate_failures) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true) }

  before do
    MB::Sound.rewind
    allow(MB::Sound).to receive(:live?).and_return(true)
  end

  after do
    session.close
    MB::Sound.rewind
  end

  # The hints among what +code+ prints.
  def said(code)
    out = $stdout
    $stdout = StringIO.new
    MB::Sound::Session.with_context(session: session) { MB::Sound.module_eval(code) }
    $stdout.string.lines.grep(/run into each other/).join
  ensure
    $stdout = out
  end

  pluck = ->(more = '', synth = '') { "{ |c| c.synth(voices: 1#{synth}) { |v| v.hz.saw * v.amp_env(0.002, 0.15, 0, 0.05)#{more} } }" }
  echo = 'seq(C3, G3).n4.loop.echo(3.n16, 2)'

  def struck(blocks = 180)
    x = Numo::DFloat.cast(SpecBuffers.join(Array.new(blocks) { session.process_buffer[0].dup }))
    x[72_000..].abs.max
  end

  it 'says it once for a track, with a turn that strikes them' do
    text = said("track(:x, #{echo}) #{pluck.()}; bg :x")
    expect(text).to include('.legato(false)')
    expect(struck).to be < 1e-3
    turn = text[/turn :\S+, false/]
    said(turn)
    expect(struck).to be > 0.1
    expect(said("track(:x, #{echo}) #{pluck.()}")).to eq('')
  end

  it 'says it for an arpeggio with a long gate, and where a tweak makes one' do
    expect(said("track(:x, seq([C3, E3, G3]).n1.loop.arp(:up, 16, gate: 1.5)) #{pluck.()}")).to include('track :x')
    expect(said("track(:y, seq(C3, G3).n4.loop) #{pluck.()}; bg :y")).to eq('')
    expect(said('tweak(:y) { it.echo(3.n16, 2) }')).to include('turn :"y/amp_env/legato", false')
  end

  it 'says nothing of what was written, what strikes, or what has voices' do
    lines = {
      'seq(C3, G3).n4.legato(1).loop' => pluck.(), 'seq(C3, ~G3, C3).n4.loop' => pluck.(), 'seq(C3, G3).n4.loop' => pluck.(),
      "#{echo} # word" => pluck.('.legato(false)'), "#{echo} # meant" => pluck.('.legato(true)'), "#{echo} # add" => pluck.('', ', retrigger: :add'),
      "#{echo} # synth" => pluck.('', ', legato: false'), "#{echo} # voices" => pluck.().sub('voices: 1', 'voices: 4'), "#{echo} # held" => pluck.().sub('0.15, 0,', '0.15, 0.5,'),
    }
    lines.each_with_index { |(clip, patch), i| expect(said("track(:t#{i}, #{clip[/\A[^#]+/].strip}) #{patch}")).to eq(''), clip }
  end
end

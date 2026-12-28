# `ruby :pad, expand: true`: a track's library instrument written out as the
# track's own block, which pasted over the playing track changes nothing heard
# (the maintainer, 2026-12-27: "I wanted `update!` to expand the track
# definition to a block instead of a library symbol").
RSpec.describe MB::Sound::GraphIO::SetWriter::Expanded do
  let(:sound) { MB::Sound }

  before { allow(MB::Sound::UI).to receive(:show).and_return(nil) }

  after do
    @sessions&.each(&:close)
    MB::Sound.rewind
  end

  let(:chord) { 'chords = seq([A3, C4, E4]).len(8.bars).loop.named(:chords)' }
  let(:same) { [-Float::INFINITY] }

  # A Session with +lines+ run and :pad playing for +buffers+; the block gets it.
  def session(*lines, buffers: 20)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(realtime: false, output: out)
    (@sessions ||= []) << s
    MB::Sound::Session.with_context(session: s) do
      paste(lines.join("\n"))
      MB::Sound.bg(:pad)
      buffers.times { s.process_buffer }
      yield s
    end
    out.captured.then { |d| d.is_a?(Array) ? d : d.to_a }.map { |c| Numo::DFloat.cast(c) }
  end

  def quietly
    old = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = old
  end

  # Runs +code+ as the console does.
  def paste(code) = quietly { sound.module_eval(code, '(typed)', 1) }

  def expanded(name = :pad) = quietly { sound.ruby(name, expand: true) }

  def entry_of(s) = MB::Sound::Arrangement::InstrumentPatch.entry_of(s.arrangement.tracks[:pad].patch)

  # The knobs of +s+: { name => [value (where a turn on its way lands), cables] }.
  def knobs(s) = s.knobs.transform_values { |k| [s.queued_turn_value(k) || k.latest_value, k.cables.map(&:name)] }

  # The difference (dB under the peak) of each 1/6 s between the track of
  # +lines+ with +turns+ playing on, and with its expanded code pasted over it
  # in the middle of a held chord.  The knobs stay as they are, but +except+.
  # +again+ is a line that the first one types there, in place of nothing.
  def pasted(*lines, turns: {}, more: nil, buffers: 200, except: nil, again: nil)
    code = nil
    before = after = nil
    a, b = [false, true].map { |over|
      session(*lines) { |s|
        turns.each { |k, v| sound.turn(:"pad/#{k}", v) }
        paste(more) if more
        40.times { s.process_buffer }
        if over
          code = expanded
          before = knobs(s)
          paste(code)
        elsif again
          paste(again)
        end
        buffers.times { s.process_buffer }
        next unless over
        after = knobs(s)
        yield s, code if block_given?
      }
    }
    [before, after].each { |h| h.reject! { |k, _| k.to_s.match?(except) } } if except
    expect(after).to include(before), code # (a choice read as the voice builds is a knob in code: a filter's slope)
    peak = a.map { |c| c.abs.max }.max
    expect(peak).to be > 0.003
    d = a.zip(b).map { |x, y| (x - y[0...x.length]).abs }
    (0...d[0].length).step(8000).map { |i| m = d.map { |c| c[i...[i + 8000, c.length].min].max }.max; m == 0 ? -Float::INFINITY : 20 * Math.log10(m / peak) }
  end

  it 'prints the clip, the line, the param lines at their turned values, and the synth, which goes on as it was in one undo step' do
    diffs = pasted(chord, 'track :pad, chords, L.inst.acid, fx: L.fx.hall, level: -10.db', turns: { cutoff: 900, 'filter/cutoff': 80, 'fx/decay': 5 }) { |s, code|
      expect(code).to match(/\Achords = seq\(.*\n# L\.inst\.acid: .*\ntrack :pad, chords, fx: :hall, level: -10\.0\.db do \|source\|\n  cutoff = param :cutoff, \(40\.0\.\.4000\.0\)\.at\(900\.0\)/)
      expect(code).to include('synth(source, voices: 1)', 'filter(:highpass, cutoff: 80', '# slides (~A2)')
      expect(code).to end_with("end\n# (:pad keeps these when this goes over it; anywhere else, type them too)\n# turn :\"pad/fx/decay\", 5\n")
      expect(entry_of(s)).to be_nil
      paste('undo')
      expect(entry_of(s).name).to eq(:acid)
    }
    expect(diffs.uniq).to eq(same)
  end

  it 'keeps live cables, a follow, and the turned numbers of named nodes, pasted twice too' do
    wires = [
      'wire :"pad/cutoff", 2.hz.lfo, 1.oct', 'wire :"pad/filter/drive", 1.hz.lfo, 0.2', 'wire :"pad/cutoff", :velocity, 1.oct',
      'turn :"pad/fenv", 0.3.hz.lfo.at(0..2)',
    ]
    diffs = pasted(chord, 'track :pad, chords, L.inst.init', turns: { resonance: 0.5, 'filter/drive': 2, 'osc1/phase': 0.25 }, more: wires.join("\n")) { |s, code|
      expect(code).to include('drive: 2', '# wire :"pad/filter/drive", 1.hz.lfo, 0.2', '# turn :"pad/osc1/phase", 0.25')
      expect(code.lines.grep(/^(wire|turn)/)).to eq([])
      names = knobs(s).transform_values(&:last)
      paste(expanded)
      130.times { s.process_buffer }
      expect(knobs(s).transform_values(&:last)).to eq(names)
    }
    expect(diffs.uniq).to eq(same)
  end

  it 'plays on through a number changed in its middle, the chord held' do
    a, b = [false, true].map { |change|
      session(chord, 'track :pad, chords, L.inst.init') { |s|
        code = expanded
        expect(code).to include('0.5.oct), fenv)').and include('* amp * 1.8')
        paste(change ? code.sub('* amp * 1.8', '* amp * 0.9') : code)
        200.times { s.process_buffer }
        synth = s.player_graph(:pad).flat_map { |n| [n, *n.graph] }.grep(MB::Sound::Synth).first
        expect(synth.active_voices.length).to eq(3) if synth.respond_to?(:active_voices)
      }
    }
    x = a[0][-40_000..-1]
    y = b[0][-40_000..-1]
    expect((x * 0.5 - y).abs.max).to be < x.abs.max * 1e-5
    # (no gap and no new strike where it lands, at 2 s)
    steps = ->(d) { d[1..-1] - d[0..-2] }
    joined = b[0][95_000...105_000]
    expect(steps.(joined).abs.max).to be <= steps.(a[0]).abs.max * 1.01
  end

  it 'prints a track of your own code with its clip, effects, and params, by `ruby :pad` too where it has an effect' do
    mine = 'track(:pad, chords, fx: L.fx.hall) { |m| cut = param(:cut, (20.0..5000.0).at(500.0)); synth(m) { |v| v.hz.saw.lp4(cut) * v.amp_env } }'
    diffs = pasted(chord, mine, turns: { cut: 900, 'lp4/resonance': 0.4 }) { |_, code|
      expect(code).to include("track :pad, chords, fx: :hall do |m|\n  cut = param :cut, (20.0..5000.0).at(900.0)\n").and include('lp4(cut, resonance: 0.4)')
      # (it had the hall's knobs as params of the block: `fx/decay = param(...)`)
      expect(quietly { sound.ruby(:pad) }).to eq(expanded)
    }
    expect(diffs.uniq).to eq(same)
  end

  # (the review's: written once for every voice, not for one; `with`'s values;
  # what a param is bound to; seeds the code never named; names)
  {
    'an envelope whose numbers are turned, in every voice' =>
      ['track :pad, chords, L.inst.reed_piano', { 'amp_env/segment[1]/curve': 25, 'env/attack': 0.02 }, /v\.env\(0\.02,/],
    'the numbers that `with` gave' => ['track :pad, chords, L.inst.init.with(filter: { drive: 2 })', {}, /resonance: reso, drive: 2/],
    'a param bound to a knob of the set' => ["knob :cut, (200.0..5000.0).at(700.0)\ntrack :pad, chords, L.inst.init\nbind :pad, cutoff: :cut", {}, /cutoff = knob\(:cut\)/],
    'a unison of your own, which draws its phases' => ['track(:pad, chords) { |m| synth(m) { |v| v.hz.saw.unison(3, detune: 10).lp4(800) * v.amp_env } }', {}, /\A(?!.*seed)/m],
    'your own code reading a knob of the set' => ["knob :cut, (200.0..5000.0).at(700.0)\ntrack(:pad, chords) { |m| synth(m) { |v| v.hz.saw.lp4(knob(:cut)) * v.amp_env } }", {}, /lp4\(knob\(:cut\)\)/],
    'params named like a word of Ruby, or like the notes' =>
      ['track(:pad, chords) { |midi| a = param(:end, (0.0..1.0).at(0.5)); b = param(:midi, (0.0..1.0).at(0.5)); synth(midi) { |v| v.hz.saw.lp4(800) * a * b * v.amp_env } }', {}, /end_ = param :end/],
  }.each do |what, (lines, turns, text)|
    it "plays on: #{what}" do
      diffs = pasted(chord, lines, turns: turns, except: (/pad\/cutoff/ if what.include?('bound'))) { |_, code| expect(code).to match(text) }
      expect(diffs.uniq).to eq(same)
    end
  end

  it 'prints a kit with every setting at its value, what else it was given too' do
    session("beat = grid(16, kick: 'x...x...x...x...').to_clip.loop", 'track :pad, beat, L.kit.tr909.with(shuffle: 2)') { |s|
      sound.turn(:'pad/kick/decay', 0.4)
      4.times { s.process_buffer }
      code = expanded
      expect(code).to include('L.kit.tr909.with(', 'shuffle: 2', 'decay: 0.4', 'the voices are drum code of their own')
      paste(code)
      130.times { s.process_buffer }
      expect(s.knob_named(:'pad/kick/decay').value).to eq(0.4)
      expect(expanded).to eq(code)
      paste('undo')
      expect(entry_of(s).given.keys).to eq([:shuffle])
    }
  end

  it 'says what it is for where there is no track' do
    session(chord, 'track :pad, chords, L.inst.acid') {
      expect { sound.ruby(:pda, expand: true) }.to raise_error(ArgumentError, /:pda is no track \(did you mean :pad\?\)/)
      expect { sound.ruby(220.hz.saw, expand: true) }.to raise_error(ArgumentError, /writes out a track's instrument/)
      expect(quietly { sound.ruby(MB::Sound::L.inst.acid, expand: true) }).to eq(quietly { sound.ruby(MB::Sound::L.inst.acid) })
    }
  end

  it 'is where `update!` points when nothing is turned' do
    session(chord, 'track :pad, chords, L.inst.acid') { |s|
      expect(sound.update!(:pad).to_s).to include("nothing turned: update! makes turned values the sound's own; `ruby :pad, expand: true` prints its code")
      sound.turn(:'pad/cutoff', 900)
      4.times { s.process_buffer }
      expect(sound.update!(:pad).to_s).to include('1 parameter written')
    }
  end

  it 'prints code that builds, with every number inside every shipped instrument turned', slow: true do
    wrong = MB::Sound::Library.index.entries.select { |e| e.kind == :instrument && e.shelf.shipped? }.filter_map do |e|
      session("chords = #{MB::Sound::Library::Source.clip(e)}.named(:chords)", "track :pad, chords, #{e.head_path}", buffers: 2) { |s|
        c = s.container_track(:pad)
        c.panel_scan
        c.knobs.each { |k| k.set(k.latest_value * 0.83, frame: 0) if k.cell&.container.equal?(c) && k.latest_value.is_a?(Numeric) && !k.spec.choices? && !k.spec.param&.stepped? }
        2.times { s.process_buffer }
        paste(expanded)
      }
      @sessions.each(&:close).clear
      nil
    rescue SyntaxError, StandardError => x
      "#{e.name}: #{x.class} #{x.message.lines.first(3).join[0, 300]}"
    end
    expect(wrong).to eq([])
  end

  # The reverbs of documents from before set format 50 say their level in
  # numbers when written out, and the level glides there for 5 ms where the
  # code lands: up to 8 dB under the peak for that moment, then -100 dB or less.
  def self.old_reverb?(entry) = MB::Sound::Library::Source.text(entry).match?(/level: -?[\d.]+\.db[,)].*\n(?!.*track)/)

  # A held note of these starts over when any line of the track is typed again,
  # the preset's own too, so they are compared with that.
  def self.starts_over?(entry) = entry.family == :bass808 || entry.name == :jungle_breaks

  # (a bit crusher, whose steps round the other way now and then)
  def self.floor_of(entry) = %i[ambient_harp ambient_koto].include?(entry.name) ? -50 : -100

  MB::Sound::Library.index.entries.select { |e| e.kind == :instrument && e.shelf.shipped? }.group_by(&:family).each do |family, entries|
    entries.each_slice(20).with_index do |list, i|
      it "expands every shipped #{family} instrument (#{i + 1}), turned, over its held note without a change", slow: true,
        render_budget: { seconds: list.length * 8, reason: 'each instrument twice, 3.5 s' } do
        wrong = list.filter_map { |e|
          name, prm = e.params.find { |_, p| p.default.is_a?(Numeric) && !p.stepped? && p.range.is_a?(Range) }
          v = MB::Sound::Param.magnitude(prm.default).to_f * 0.8 if prm
          v = nil if v && v < MB::Sound::Param.magnitude(prm.range.begin).to_f
          role = MB::Sound::Library::Bench.role_of(e)
          clip = role == :drums || e.name.to_s.match?(/kit|breaks/) ? "#{MB::Sound::Library::Source.clip(e)}.loop.named(:chords)" : chord.delete_prefix('chords = ')
          line = "track :pad, chords, #{e.head_path}"
          diffs = pasted("chords = #{clip}", line, again: ("chords = #{clip}\n#{line}" if self.class.starts_over?(e)), turns: v ? { MB::Sound::Session::Name.param(:pad, name).to_s.delete_prefix('pad/') => v } : {}, buffers: 150, except: (self.class.old_reverb?(e) ? %r{/(reverb/level|retrigger)\z} : %r{/retrigger\z})) # (an envelope's goes by its attack, and the code printed has the turned one)
          @sessions.each(&:close).clear
          next if diffs.uniq == same
          loud = diffs.each_with_index.select { |d, _| d > self.class.floor_of(e) }
          "#{e.name}: #{loud.map { |d, at| "#{d.round(1)} dB at #{(at / 6.0).round(2)} s" }.join(', ')}" unless loud.empty? || (loud.length == 1 && loud[0][1] == 12 && self.class.old_reverb?(e))
        }
        expect(wrong).to eq([])
      end
    end
  end
end

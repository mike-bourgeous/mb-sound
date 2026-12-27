# Graph-io phase 2: graph documents (.mbg.rb), loaded by walking their Prism
# syntax tree (GraphIO::Loader, no eval), written by GraphIO.dump, and kept
# as presets.
require 'open3'
require_relative '../../../support/graph_sweep'

RSpec.describe(MB::Sound::GraphIO, :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:midi_path) { File.expand_path('../../../test_data/c_major.mid', __dir__) }
  let(:audio_path) { File.expand_path('../../../test_data/arp_a7.flac', __dir__) }

  def render(graph, buffers: 20, size: 512)
    RecipeHelpers.render(graph, buffers: buffers, size: size)
  end

  # Expects +text+ to fail to load with a LoadError on +line+ whose
  # message matches +message+.
  def expect_load_error(text, line, message, **opts)
    expect { io.load(text, **opts) }.to raise_error(io::LoadError) { |e|
      expect(e.message).to match(message)
      expect(e.line).to eq(line) if line
      expect(e.message).to include(":#{line}:") if line
    }
  end

  # The text of a document without the line that changes every save.
  def stable(doc)
    doc.sub(/saved: "[^"]*"/, 'saved: ...')
  end

  describe '.load' do
    it 'loads the Ruby that to_ruby prints, without a header' do
      g = 220.hz.saw.filter(:lowpass, cutoff: 800).delay(1.n16.dotted).softclip
      h = io.load(g.to_ruby)
      expect(h.to_ruby).to eq(g.to_ruby)
      expect(render(h)).to eq(render(220.hz.saw.filter(:lowpass, cutoff: 800).delay(1.n16.dotted).softclip))
    end

    it 'keeps tempo-synced pitches and LFOs tempo-synced' do
      make = -> { 220.hz.saw.lp4(1.bar.hz.transpose(-12).lfo.at(260..700)) + 3.n16.lfo.at(0.1) }
      code = make.().to_ruby
      expect(code).to include('1.bar.hz.transpose(-12)', '3.n16.hz.lfo') # (not 0.5.hz: the frequency at 120 BPM)
      expect(render(io.load(code), buffers: 300)).to eq(render(make.(), buffers: 300))
    end

    it 'binds inputs by name, from the header or to_ruby\'s inputs comment' do
      notes = MB::Sound::Notes.new(midi_path)
      synth = MB::Sound.synth(notes, voices: 2) { |v| v.hz.saw * v.amp_env }
      code = synth.to_ruby(inputs: { midi: notes })
      expect(code).to start_with('# inputs: midi')

      a = render(synth, buffers: 40)
      b = render(io.load(code, inputs: { midi: MB::Sound::Notes.new(midi_path) }), buffers: 40)
      expect(RecipeHelpers.max_diff(a, b)).to eq(0)
    end

    it 'raises for missing inputs and warns about extra ones' do
      expect_load_error("inputs :input\ninput.softclip", nil, /missing input input \(give input: \.\.\.\)/)
      expect { io.load("220.hz.saw", inputs: { input: 1.constant }) }.to output(/ignoring input: \(the document.s inputs: none\)/).to_stderr
      # ux-fix-1 item 11: a mistyped knob or param is suggested
      expect { io.load("knob :cut, 800.0, range: 100.0..8000.0\n220.hz.saw.filter(:lowpass, cutoff: cut)", inputs: { cutt: 2000 }) }
        .to output(/ignoring cutt: \(the document.s inputs: none; params and knobs: cut\) \(did you mean cut:\?\)/).to_stderr
    end

    it 'reads a header with the format, metadata, inputs, and params' do
      doc = <<~RUBY
        # A comment
        graph 53, name: "fuzz", kind: :effect, saved: "2026-10-11T00:00:00Z", mb_sound: "0.12.0"
        inputs :input
        param :drive, 2.0, range: 1.0..10.0, description: "Gain into the clipper", cc: 7

        (input * drive).softclip
      RUBY
      d = io.parse(doc)
      expect(d.name).to eq('fuzz')
      expect(d.kind).to eq(:effect)
      expect(d.inputs).to eq([:input])
      expect(d.params.transform_values { |sp| sp.except(:param) }).to eq(drive: { value: 2.0, range: 1.0..10.0, description: 'Gain into the clipper', cc: 7 })
      expect(d.declarations[:drive]).to eq(MB::Sound::Param.declare(:drive, (1.0..10.0).at(2.0), description: 'Gain into the clipper', cc: 7))
      expect(d.declarations[:drive].document_line).to eq('param :drive, (1.0..10.0).at(2.0), cc: 7, description: "Gain into the clipper"')

      g = io.load(doc, inputs: { input: 0.25.constant }, params: { drive: 3 })
      expect(g.sample(64).to_a).to eq((0.25.constant * 3.constant).softclip.sample(64).to_a)
      expect(io.document_of(g)[:drive]).to eq(3)
    end

    it 'refuses documents of a newer format' do
      expect_load_error("graph #{io::FORMAT + 1}\n220.hz.saw", 1, /format #{io::FORMAT + 1}, newer than this mb-sound reads \(#{io::FORMAT}\)/)
    end

    it 'keeps the header first' do
      expect_load_error("220.hz.saw\ninputs :input\ninput", 2, /inputs belongs in the header/)
      expect_load_error("inputs :input\ngraph 1\ninput", 2, /graph must come first/)
    end

    it 'needs a graph at the end' do
      expect_load_error("graph 53\n", nil, /no graph/)
      expect_load_error("x = 220.hz.saw\n3", 2, /last line must be a graph/)
    end

    it 'gives line numbers and did_you_mean hints for unknown names and methods' do
      expect_load_error("x = 220.hz.saw\nx.softclp", 2, /softclp isn't a graph method of a Tone \(did you mean softclip/)
      expect_load_error("osc = 220.hz.saw\nosk.softclip", 2, /undefined name osk \(did you mean osc/)
      expect_load_error("220.hz.saw.filter(:lowpass, cutoff: 800).dleay(0.1)", 1, /did you mean delay/)
      expect_load_error("Filter::Biquadd.new", 1, /unknown constant Filter::Biquadd \(did you mean Filter::Biquad/)
      expect_load_error("x = 220.hz.saw.at(\n0.5).softclip\nx.fold", 3, /fold isn't a graph method/)
    end

    it 'loads notes, unit values, build blocks, and per_voice' do
      code = <<~RUBY
        # inputs: midi
        midi.synth(voices: 3) { |v|
          base = v.hz.glide(100.ms).transpose(per_voice(-0.1..0.1))
          (base.saw.at(-6.db) + C3.sine * 0.1) * v.amp_env(0.001, 0.2, 0.5, 0.1)
        }.delay(1.n8.dotted).feedback { |fb, input| input + fb.delay(5.ms) * 0.5 }
      RUBY
      g = io.load(code, inputs: { midi: MB::Sound::Notes.new(midi_path) })
      expect(g.to_ruby).to include('base = v.hz.glide(100.ms).transpose(per_voice(-0.1..0.1))')
      expect(render(g, buffers: 100).map { |c| c.abs.max }.max).to be > 0.01
    end

    it 'prints build blocks written with it and _1 as written, and loads them back' do
      notes = MB::Sound::Notes.new(midi_path)
      g = notes.synth(voices: 2) { it.hz.saw.at(-6.db) * it.amp_env(0.01, 0.1, 0.5, 0.1) }.feedback { _2 + _1.delay(5.ms) * 0.5 }
      code = g.to_ruby(inputs: { midi: notes })
      expect(code).to include("midi.synth(voices: 2) {\n  it.hz.saw.at(-6.db) * it.amp_env(0.01, 0.1, 0.5, 0.1)\n}")
      expect(code).to include(".feedback {\n  _2 + _1.delay(5.ms) * 0.5\n}")
      notes2 = MB::Sound::Notes.new(midi_path)
      g2 = io.load(code, inputs: { midi: notes2 })
      expect(g2.to_ruby(inputs: { midi: notes2 })).to eq(code)
      want = MB::Sound::Notes.new(midi_path).synth(voices: 2) { |v| v.hz.saw.at(-6.db) * v.amp_env(0.01, 0.1, 0.5, 0.1) }.feedback { |fb, i| i + fb.delay(5.ms) * 0.5 }
      expect(render(g2, buffers: 40)).to eq(render(want, buffers: 40))
    end
  end

  describe 'graph sweep round trips' do
    # Factories whose graphs can't be written yet, and why (phase 3)
    not_representable = {
      'wavetable sample mode reset' => "a Wavetable that isn't a library table",
      'ArrayInput' => "can't print a Numo::SFloat",
      'MixSource (master chain input)' => 'a class defined outside the library',
      'sampler voices (SamplerVoice)' => 'a Sample made from audio in memory',
      'sampler stereo bounce (bounce follows the graph)' => 'a Sample made from audio in memory',
      'drums kit builder, stereo sample voices' => 'the kit block uses wood from the code around it',
      'grains (Grains)' => 'a Sample made from audio in memory',
      'sampler zone values (ZoneValue), pans, layers' => 'a Sample made from audio in memory',
      'sampler drum kit by roles (Instrument#remap_keys)' => 'a Sample made from audio in memory',
      'per-note pitch and reverse (drummer chops)' => 'a Sample made from audio in memory', # (per_note_marks_spec.rb round trips reverse marks on a 909)
      'sampler choke groups (SamplerVoice choke)' => 'a Sample made from audio in memory',
      'sampler voices ending with their sound (ends: :envelope)' => 'a Sample made from audio in memory',
      'sampler DC filter after the voices (dc: :remove)' => 'a Sample made from audio in memory', # (sampler_dc_spec.rb round trips sf2's dc:)
      'sampler pitch reach (partial levels growing)' => 'a Sample made from audio in memory', # (sampler_reach_levels_spec.rb plays SoundFonts)
      'sampler reads (:optimal6, :optimal, raw stretched sinc)' => 'a Sample made from audio in memory', # (sampler_reader_spec.rb round trips a raw read)
      'loop players (LoopPlayer)' => 'a Sample made from audio in memory',
      'region lanes (RegionPlayer)' => 'a Sample made from audio in memory', # (region_player_spec.rb round trips a lane of breakbeat(:jungle))
      'sampler lanes (a tracker channel)' => 'a Sample made from audio in memory',
      'capture tap (CaptureTap)' => "can't print a MB::Sound::Sampler::AudioCapture",
      'convolve (Convolver)' => 'a Sample made from audio in memory',
      'convolve attack curve and impulse width (convolve-attack-1)' => 'a Sample made from audio in memory', # (convolver_spec.rb round trips a file impulse with these options)
    }.freeze

    # Factories whose documents keep values but not moves: they save with a
    # comment and load, but render differently
    values_only = {
      'knob moves (Knob, Knob::Reader: a ramp, a jump, a followed node)' => '# :sweep was about to move (changes queued) when saved',
      'drums with knob settings (live kit knobs)' => '# :kd was about to move (changes queued) when saved',
      'slot handing over (spill-over)' => '# slot :hand was about to swap (a swap queued) when saved',
      'slot handing over (crossfade)' => '# slot :hand was about to swap (a swap queued) when saved',
      'slot handing over (spill-over, ring cap)' => '# slot :hand was about to swap (a swap queued) when saved',
    }.freeze

    it 'lists the comment of every factory in GraphSweep::PERFORMANCE_STATE' do
      expect(values_only.keys).to match_array(GraphSweep::PERFORMANCE_STATE.keys)
    end

    GraphSweep.factories.each do |name, factory|
      it "saves and loads #{name}" do
        MB::Sound.seed(1)
        graph = factory.call(GraphSweep::Context.new)
        if not_representable.key?(name)
          expect { io.dump(graph) }.to raise_error(io::DumpError, /#{Regexp.escape(not_representable[name])}/)
          next
        end
        if values_only.key?(name)
          doc = io.dump(graph, name: 'sweep')
          expect(doc).to include(values_only[name])
          expect(render(io.load(doc), buffers: 6, size: 128).map { |c| c.abs.max }.max).to be > 0
          next
        end

        doc = io.dump(graph, name: 'sweep')
        ref = render(graph, buffers: 6, size: 128)
        MB::Sound.seed(77)
        loaded = io.load(doc)
        expect(RecipeHelpers.max_diff(ref, render(loaded, buffers: 6, size: 128))).to eq(0), doc
        expect(stable(io.dump(loaded, name: 'sweep'))).to eq(stable(doc))
      end
    end
  end

  describe 'knobs' do
    let(:knob) { MB::Sound::GraphNode::Knob.new(:cut, 800, range: 50..4000, curve: :exp, unit: 'Hz', cc: 74) }
    let(:graph) { 110.hz.saw.filter(:lowpass, cutoff: knob, quality: 2).lp4(knob) }

    it 'saves knobs as knob lines and loads them back as one knob' do
      doc = io.dump(graph, name: 'k')
      expect(doc).to include('knob :cut, (50..4000).at(800), curve: :exp, unit: "Hz", cc: 74')
      expect(doc).to include('filter(:lowpass, cutoff: cut, quality: 2).lp4(cut)')
      loaded = io.load(doc)
      d = io.document_of(loaded)
      expect(d.knob?(:cut)).to eq(true)
      expect(d.knob_nodes[:cut].length).to eq(1)
      expect(d.knob_nodes[:cut][0]).to be_a(MB::Sound::GraphNode::Knob)
      expect(d.knob_nodes[:cut][0].spec).to eq(knob.spec)
      expect(RecipeHelpers.max_diff(render(graph, buffers: 6, size: 128), render(loaded, buffers: 6, size: 128))).to eq(0)
      expect(stable(io.dump(loaded))).to eq(stable(doc))
    end

    # (train 123: a cue's warm-up of a track reading its panel knob
    # :"t1/release" saved the body's use as `t1/release`, which loads as an
    # undefined name t1)
    it 'saves a knob whose name is a path as knob(:"t1/release") and loads it back' do
      k = MB::Sound::GraphNode::Knob.new(:"t1/release", 0.12, range: 0.001..10.0, curve: :exp)
      g = 110.hz.saw.lp4(800).adsr(0.01, 0.2, 0.8, k).lp4(k * 4000)
      doc = io.dump(g, name: 'k')
      expect(doc).to include('knob :"t1/release", (0.001..10.0).at(0.12), curve: :exp')
      expect(doc).to include('knob(:"t1/release")')
      expect(doc).not_to match(%r{[^"]t1/release})
      d = io.document_of(io.load(doc))
      expect(d.knob_nodes[:"t1/release"].length).to eq(1)
      expect(d.knob_nodes[:"t1/release"][0].spec).to eq(k.spec)
    end

    it 'overrides knob values on load and turns them with Document#set' do
      doc = io.dump(graph, name: 'k')
      loaded = io.load(doc, params: { cut: 2000 })
      k = io.document_of(loaded).knob_nodes[:cut][0]
      expect(k.value).to eq(2000)
      io.document_of(loaded)[:cut] = 300
      loaded.sample(800)
      loaded.sample(800)
      expect(k.value).to be_within(1e-3).of(300)
      expect(io.dump(loaded)).to include('knob :cut, (50..4000).at(300)')
    end

    it 'saves a moving knob at its current value with a comment' do
      knob.ramp_to(3000, frames: 48000, frame: 0)
      3.times { graph.sample(800) }
      doc = io.dump(graph, name: 'k')
      v = knob.value
      expect(doc).to match(/^# :cut was ramping to 3000 when saved; documents keep knob values, so it holds /)
      expect(io.document_of(io.load(doc)).knob_nodes[:cut][0].value).to eq(v)
    end

    it 'checks knob lines' do
      expect { io.load("knob :cut, 800, range: 0..4000, curve: :exp\n1.constant") }.to raise_error(io::LoadError, /range can't include or cross 0/)
      expect { io.load("knob :cut, 800, flavor: 1\n1.constant") }.to raise_error(io::LoadError, /unknown knob option flavor/)
      expect { io.load("param :cut, 1\nknob :cut, 800\n1.constant") }.to raise_error(io::LoadError, /declared twice/)
    end

    it 'refuses two knobs with one name' do
      a = MB::Sound::GraphNode::Knob.new(:x, 0.5)
      b = MB::Sound::GraphNode::Knob.new(:x, 0.25)
      expect { io.dump(a + b) }.to raise_error(io::DumpError, /two different knobs are named :x/)
    end
  end

  describe 'params' do
    let(:doc) {
      <<~RUBY
        graph 53, name: "tremolo", options: { voices: 4 }
        inputs :input
        param :depth, 0.5, range: 0.0..1.0
        param :rate, 4.0, range: 0.5..20.0

        input * (1 - depth * rate.tone.sine.lfo.at(0..1))
      RUBY
    }

    it 'overrides defaults and makes a Constant per use' do
      a = io.load(doc, inputs: { input: 1.constant })
      b = io.load(doc, inputs: { input: 1.constant }, params: { depth: 0 })
      expect(render(b, buffers: 2).first.to_a.uniq).to eq([1.0])
      expect(render(a, buffers: 20).first.min).to be < 0.55
      expect(io.document_of(a).knob_nodes[:depth].length).to eq(1)
    end

    it 'changes every Constant of a param with Document#set' do
      g = io.load(doc, inputs: { input: 1.constant })
      io.document_of(g)[:depth] = 0
      g.sample(10)
      expect(g.sample(10).to_a.uniq).to eq([1.0])
    end

    # (a fitted kick loaded and saved had lost them all, and didn't load again)
    it "keeps on a re-save a param and a knob that only a kit's voice reads (old-forms-1)" do
      text = "graph #{io::FORMAT}, name: \"k\"\ninputs midi: :notes\nparam :boom, (30.0..110.0).at(51.0)\nknob :len, (0.1..2.0).at(0.4)\n\n" \
             "kit(midi, seed: 1) { voice(:kick) { |h| h.mix(h.body(boom, decay: len)) } }\n"
      load = ->(t) { io.load(t, inputs: { midi: MB::Sound.seq(36).n4.loop }) }
      again = io.dump(load.(text))
      expect(again.lines.drop(3)).to eq(text.lines.drop(1))
      expect(render(load.(again), buffers: 10)).to eq(render(load.(text), buffers: 10))
    end

    it 'prints params back as names and keeps them on a re-save' do
      g = io.load(doc, inputs: { input: 1.constant }, params: { rate: 2.5 })
      again = io.dump(g)
      expect(again).to include("param :depth, (0.0..1.0).at(0.5)\nparam :rate, (0.5..20.0).at(2.5)")
      expect(again).to include('input * (1 - depth * rate.tone.sine.lfo.at(0..1))')
      expect(again).to include('options: { voices: 4 }')
    end

    it 'reads a description from the header and keeps it on a re-save' do
      described = doc.sub('graph 53, name: "tremolo",', 'graph 53, name: "tremolo", description: "A \\"wobbly\\" tremolo",')
      expect(io.parse(described).description).to eq('A "wobbly" tremolo')
      g = io.load(described, inputs: { input: 1.constant })
      expect(io.document_of(g).description).to eq('A "wobbly" tremolo')
      expect(io.dump(g)).to include('description: "A \\"wobbly\\" tremolo"')
      expect(io.dump(g, meta: { description: 'Calmer' })).to include('description: "Calmer"')
      expect(io.parse(doc).description).to be_nil
    end

    it 'reads the canonical ranged spelling in param and knob lines' do
      d = io.parse("graph 53\nparam :depth, (0.0..1.0).at(0.5)\nknob :cut, 800.0.in(100.0..8000.0), curve: :exp\n1.constant")
      expect(d.params[:depth][:range]).to eq(0.0..1.0)
      expect(d.params[:cut][:range]).to eq(100.0..8000.0)
      expect(d.declarations[:cut].curve).to eq(:exp)
      expect_load_error("param :x, (0.0..1.0).at(0.5), range: 0.0..2.0\nx", 1, /give the range once/)
      expect_load_error("param :x, 5.0, range: 0.0..1.0\nx", 1, /param x: the default 5.0 is outside 0.0..1.0/)
    end

    it 'raises for unknown params, baked options, and non-numbers' do
      expect { io.load(doc, inputs: { input: 1.constant }, params: { dpeth: 1 }) }.to raise_error(io::LoadError, /no param dpeth \(did you mean depth/)
      expect { io.load(doc, inputs: { input: 1.constant }, params: { voices: 2 }) }.to raise_error(io::LoadError, /voices was baked into this patch/)
      expect { io.load(doc, inputs: { input: 1.constant }, params: { depth: 'x' }) }.to raise_error(io::LoadError, /needs a number/)
      expect { io.load(doc, inputs: { input: 1.constant }, params: { depth: 2 }) }.to raise_error(MB::Sound::Param::Error, /param depth: 2 is outside/)
      expect_load_error("param :x, 1\nx = 3.constant\nx", 2, /x is an input or param and can't be assigned/)
      expect_load_error("param :x, :y\nx", 1, /needs a number/)
      expect_load_error("param :x, 1, rnage: 1..2\nx", 1, /unknown param option rnage/)
    end

    context 'when bound by the caller to a node or a Session knob' do
      let(:session) {
        out = MB::Sound::NullOutput.new(channels: 1, sleep: false, buffer_size: 800)
        MB::Sound::Session.new(master_gain: 1, output: out, channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
      }

      after { session.close }

      it 'reads a graph node for every use of the param, and Document#set refuses to change it' do
        depth = 0.constant
        g = io.load(doc, inputs: { input: 1.constant }, params: { depth: depth })
        expect(render(g, buffers: 4).flat_map(&:to_a).uniq).to eq([1.0])
        d = io.document_of(g)
        expect(d.knob_nodes).not_to have_key(:depth)
        expect(d.param_values[:depth]).to eq(0.5) # the document's default stays
        expect { d[:depth] = 1 }.to raise_error(ArgumentError, /bound to a node/)
      end

      it 'reads a knob of the Session named by a Symbol' do
        knob = session.knob(:wobble, 0, range: 0..1)
        g = io.load(doc, inputs: { input: 1.constant }, params: { depth: :wobble }, session: session)
        expect(render(g, buffers: 4).flat_map(&:to_a).uniq).to eq([1.0])
        expect(g.to_ruby).to include('knob(:wobble)')
        expect { io.document_of(g)[:depth] = 1 }.to raise_error(ArgumentError, /bound to knob :wobble \(turn :wobble instead\)/)
        expect(knob.value).to eq(0)

        expect { io.load(doc, inputs: { input: 1.constant }, params: { depth: :wobbel }, session: session) }
          .to raise_error(io::LoadError, /param depth: No knob :wobbel.*Did you mean\?.*wobble/m)
      end

      it 'binds a knob line to the Session knob instead of making its own' do
        k = MB::Sound::GraphNode::Knob.new(:cut, 800, range: 50..4000, curve: :exp)
        text = io.dump(110.hz.saw.lp4(k), name: 'k')
        session.knob(:brightness, 1200, range: 50..4000, curve: :exp)
        g = io.load(text, params: { cut: :brightness }, session: session)
        expect(io.document_of(g).knob_nodes).not_to have_key(:cut)
        expect(g.to_ruby).to include(':brightness')
      end

      it 'never takes knob names or nodes from document text' do
        expect_load_error("param :x, :wobble\nx", 1, /needs a number/)
        expect_load_error("param :x, 1.constant\nx", 1, /needs a number/)
      end
    end

    it 'turns script parameters into params with --save (a real script process)' do
      path = tmp_path('tape.mbg.rb')
      script = File.expand_path('../../../../bin/effects/tape_delay.rb', __dir__)
      out, status = Open3.capture2e({ 'OUTPUT_TYPE' => 'null' }, 'bundle', 'exec', 'ruby', script, audio_path, '--save', path, '-q', '--drive', '2')
      expect(status).to be_success, out
      expect(out).to include("Saved tape_delay.rb's graph to #{path}")

      text = File.read(path)
      expect(text).to include('from: "bin/effects/tape_delay.rb"')
      expect(text).to include('inputs input: :audio')
      expect(text).to include('param :drive, 2.0, description: "Input gain into the tape"')
      expect(text).to match(/options: \{ pitch: false, delay: 0\.1, /)
      expect(text).to include('(input2 * drive).delay(0.1, feedback: 0.75')

      g = MB::Sound.preset(path, input: MB::Sound.file_input(audio_path).ringdown, drive: 0.5)
      expect(io.document_of(g)[:drive]).to eq(0.5)
      expect(render(g, buffers: 10).map { |c| c.abs.max }.max).to be > 0.01
    ensure
      close_inputs(g) if g
    end
  end

  # Console forms fits print (fit-patch-2): blocks run once while building
  # are walked as document code, MB::Sound.x is the top-level x.
  describe 'build-time blocks and full names' do
    let(:clip) { MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n8.loop }

    it 'walks then blocks as document code: params and DSL calls inside, the same samples as the Ruby' do
      code = "graph #{io::FORMAT}, name: \"t\"\nparam :sq, 0.25\nparam :f, 900.0\n\n" \
             '220.hz.saw.then { |u| u + u * u * sq }.then { |x| ap = x.filter(:allpass, cutoff: f, quality: 0.5); x + ap * 0.5 }'
      g = io.load(code)
      want = 220.hz.saw.then { |u| u + u * u * 0.25 }.then { |x| ap = x.filter(:allpass, cutoff: 900.0.constant, quality: 0.5); x + ap * 0.5 }
      expect(render(g)).to eq(render(want))
      expect(io.document_of(g)[:sq]).to eq(0.25)
      expect_load_error('220.hz.saw.then { |x| 3.times { x } }', 1, /times isn't a graph method/)
    end

    it 'loads with_seed blocks, the draws inside following the seed whatever the root seed' do
      code = "# inputs: midi\nwith_seed(4) { synth(midi, voices: 1) { |v| v.hz.saw.at(0.2) + noise * 0.3 } }"
      MB::Sound.seed(1)
      want = render(MB::Sound.with_seed(4) { MB::Sound.synth(clip, voices: 1) { |v| v.hz.saw.at(0.2) + MB::Sound.noise * 0.3 } }, buffers: 10)
      MB::Sound.seed(99)
      expect(render(io.load(code, inputs: { midi: clip }), buffers: 10)).to eq(want)
      MB::Sound.seed(99)
      expect(render(io.load(code.sub('with_seed(4)', 'with_seed(5)'), inputs: { midi: clip }), buffers: 10)).not_to eq(want)
      expect_load_error("with_seed(1) { system('ls') }", 1, /`system` is never allowed/)
    end

    it 'reads MB::Sound.x as x and the Drums helpers, nothing else of MB::Sound' do
      g = io.load('MB::Sound.noise(seed: 3) * MB::Sound::Drums.decay_env(MB::Sound.seq(MB::Sound::C4).n4.loop.notes.trigger, 0.1)')
      want = MB::Sound.noise(seed: 3) * MB::Sound::Drums.decay_env(MB::Sound.seq(MB::Sound::C4).n4.loop.notes.trigger, 0.1)
      expect(render(g, buffers: 6)).to eq(render(want, buffers: 6))
      expect_load_error('MB::Sound.live = true', 1, /live= isn't a graph method of MB::Sound|never allowed/)
      expect_load_error('MB::Sound.close_outputs', 1, /close_outputs isn't a graph method of MB::Sound/)
      expect_load_error("MB::Sound::Drums.const_get(:X)", 1, /never allowed/)
    end
  end

  describe 'runtime blocks' do
    it 'loads blocks within the safe subset and prints them back' do
      code = "220.hz.saw.proc { |buf| (buf * 3).clip(-0.5, 0.5) * 2 }"
      g = io.load(code)
      expect(g.to_ruby).to eq(code)
      expect(render(g)).to eq(render(220.hz.saw.proc { |buf| (buf * 3).clip(-0.5, 0.5) * 2 }))
    end

    it 'allows math modules and its own locals in the safe subset' do
      g = io.load("220.hz.saw.proc { |buf| y = buf * Math::PI\n Numo::NMath.sin(y) }")
      expect(render(g)).to eq(render(220.hz.saw.proc { |buf| y = buf * Math::PI; Numo::NMath.sin(y) }))
    end

    it 'refuses blocks outside the subset unless named or trusted' do
      code = "220.hz.saw.proc { |buf| buf.map { |x| x } }"
      expect_load_error(code, 1, /the proc block calls map, outside the safe subset.*named_proc.*trust: :code/)
      expect_load_error("220.hz.saw.proc { |buf| buf.inplace }", 1, /calls inplace/)

      g = nil
      expect { g = io.load(code, trust: :code) }.to output(/trust: :code runs this block's saved Ruby source/).to_stderr
      expect(render(g)).to eq(render(220.hz.saw))
    end

    it 'saves and loads named procs' do
      fold = MB::Sound.named_proc(:graph_io_spec_fold) { |buf| buf.map { |x| x.abs } }
      g = 220.hz.saw.proc(&fold)
      code = g.to_ruby
      expect(code).to eq('220.hz.saw.proc(&named_proc(:graph_io_spec_fold))')
      expect(render(io.load(code))).to eq(render(220.hz.saw.proc(&fold)))
      expect_load_error('220.hz.saw.proc(&named_proc(:graph_io_spec_nope))', 1, /no named proc :graph_io_spec_nope/)
    ensure
      io.procs.delete(:graph_io_spec_fold)
    end

    it 'loads runtime blocks written with it or _1 and prints them as written' do
      [
        ['220.hz.saw.proc { it * 0.5 }', 220.hz.saw.proc { it * 0.5 }],
        ['220.hz.saw.proc { _1 * 0.5 }', 220.hz.saw.proc { _1 * 0.5 }],
      ].each do |code, want|
        g = io.load(code)
        expect(g.to_ruby).to eq(code)
        expect(render(g)).to eq(render(want))
      end
    end

    it 'loads lambda values in the subset' do
      g = io.load('220.hz.saw.proc { |b| b * 0.5 } * 2')
      expect(render(g)).to eq(render(220.hz.saw.proc { |b| b * 0.5 } * 2))
      expect_load_error('x = 3.constant; 220.hz.saw.proc { |b| b * x }', 1, /reads x from the code around it/)
    end
  end

  describe 'safety' do
    {
      'if' => ["x = 1\nif x\n 220.hz.saw\nend", 2, /if \(no flow control/],
      'ternary' => ["true ? 220.hz.saw : 330.hz.saw", 1, /if \(no flow control/],
      'unless' => ["unless false\n220.hz.saw\nend", 1, /unless/],
      'case' => ["case 1\nwhen 1 then 220.hz.saw\nend", 1, /case/],
      'while' => ["220.hz.saw\nwhile true\nend", 2, /while/],
      'until' => ["until false\nend", 1, /until/],
      'for' => ["for x in 1..3\nend", 1, /for/],
      'def' => ["def x\nend\n220.hz.saw", 1, /def/],
      'class' => ["class Foo\nend", 1, /class/],
      'module' => ["\nmodule Foo\nend", 2, /module/],
      'backticks' => ['`ls`', 1, /backticks/],
      '%x' => ['%x(ls)', 1, /backticks/],
      'system' => ["220.hz.saw\nsystem('touch /tmp/x')", 2, /`system` is never allowed/],
      'eval' => ['eval("1")', 1, /`eval` is never allowed/],
      'instance_eval' => ['220.hz.saw.instance_eval { 1 }', 1, /`instance_eval` is never allowed/],
      'send' => ['220.hz.saw.send(:softclip)', 1, /`send` is never allowed/],
      'public_send' => ['220.hz.saw.public_send(:softclip)', 1, /`public_send` is never allowed/],
      'const_get' => ['GraphNode::Mixer.const_get(:File)', 1, /`const_get` is never allowed/],
      'Kernel constant' => ["Kernel.exit", 1, /`exit` is never allowed/],
      'File' => ["File.read('/etc/passwd')", 1, /unknown constant File/],
      'Object' => ["Object.new", 1, /unknown constant Object/],
      'require' => ["require 'fileutils'", 1, /`require` is never allowed/],
      'global' => ['$x = 220.hz.saw', 1, /global variables/],
      'global read' => ['$stdout', 1, /global variables/],
      'ivar' => ['@x = 220.hz.saw', 1, /instance variables/],
      'cvar' => ['@@x', 1, /class variables/],
      'interpolation' => ['220.hz.saw.named("#{1}")', 1, /string interpolation/],
      'safe navigation' => ['220.hz.saw&.softclip', 1, /safe navigation/],
      'and' => ['220.hz.saw && 330.hz.saw', 1, /&&/],
      'or' => ['nil || 330.hz.saw', 1, /\|\|/],
      'rescue' => ['220.hz.saw rescue nil', 1, /rescue/],
      'begin' => ["begin\n220.hz.saw\nensure\nend", 1, /begin/],
      'bare proc' => ['proc { 1 }', 1, /`proc` is never allowed/],
      'bare loop' => ['loop { }', 1, /`loop` is never allowed/],
      'bare lambda' => ['lambda { 1 }', 1, /`lambda` is never allowed/],
      'splat' => ['x = [1]; 220.hz.saw.at(*x)', 1, /splats/],
      'double splat' => ['x = {}; 220.hz.saw.at(1, **x)', 1, /double splats/],
      'multiple assignment' => ['a, b = 1, 2', 1, /multiple assignment/],
      'op assign' => ["x = 1\nx += 1", 2, /operator assignment/],
      'self' => ['self', 1, /self/],
      '__FILE__' => ['__FILE__', 1, /__FILE__/],
      'regexp' => ['/x/', 1, /regular expressions/],
      'BEGIN' => ['BEGIN { }', 1, /BEGIN/],
      'syntax error' => ["220.hz.saw(\n", nil, /syntax error/],
      'method on a string' => ['"ls".freeze', 1, /freeze isn't a graph method of a String/],
      'unrecorded method' => ['220.hz.saw.instance_variables', 1, /never allowed/],
      'sampling method' => ['220.hz.saw.sample(100)', 1, /sample isn't a graph method/],
      'mb-math factorial' => ['1000000.factorial', 1, /factorial isn't a graph method/],
      'Marshal' => ["Marshal.load('x')", 1, /`load` is never allowed/],
      'Marshal constant' => ["Marshal", 1, /unknown constant Marshal/],
      'ObjectSpace' => ['ObjectSpace.each_object', 1, /unknown constant ObjectSpace/],
      'it outside a block' => ['220.hz.saw * it', 1, /undefined name it/],
      'a numbered parameter outside a block' => ['_1 * 2', 1, /undefined name _1/],
      'unsafe lambda' => ["x = ->(b) { system('ls') }", 1, /`system` is never allowed/],
      'iteration' => ['stereo(220.hz.saw, 330.hz.saw).map { |c| c }', 1, /map isn't a graph method/],
    }.each do |what, (text, line, message)|
      it "refuses #{what}" do
        expect_load_error(text, line, message)
      end
    end

    it 'never runs anything before rejecting a document' do
      flag = tmp_path('ran')
      expect_load_error("x = 220.hz.saw\nsystem('touch #{flag}')", 2, /system/)
      expect(File.exist?(flag)).to eq(false)
    end

    describe 'limits' do
      it 'caps delay lengths' do
        expect_load_error('220.hz.saw.delay(36000)', 1, /delay of 36000 seconds is over the limit of 60/)
        expect_load_error('220.hz.saw.delay(0.1, max_delay: 10.hours)', nil, /hours isn't a graph method|undefined/)
        expect_load_error('220.hz.saw.delay(0.1, max_delay: 3600.seconds)', 1, /max_delay: of 3600/)
        expect_load_error('220.hz.saw.delay(1000.bars)', 1, /delay of \d+\.?\d* seconds is over the limit/)
        expect_load_error('220.hz.saw.delay(48_000_000.samples)', 1, /over the limit/)
        expect_load_error('220.hz.saw.multitap(1, 1000)', 1, /multitap of 1000/)
      end

      it 'caps buffers, voices, copies, oversampling, and repeats' do
        expect_load_error('220.hz.saw.with_buffer(1_000_000_000)', 1, /with_buffer\(1000000000\) is over the limit/)
        expect_load_error('# inputs: midi
          midi.synth(voices: 10000) { |v| v.hz.saw }', 2, /synth\(10000\) is over the limit of 64/, inputs: { midi: MB::Sound::Notes.new(midi_path) })
        expect_load_error('220.hz.unison(1000) { |p, _i| p.saw }', 1, /unison\(1000\)/)
        expect_load_error('220.hz.saw.oversample(1000)', 1, /oversample\(1000\)/)
        expect_load_error('seq(C4, E4).repeat(1_000_000)', 1, /repeat\(1000000\)/)
        expect_load_error('silence(100_000)', 1, /silence of 100000 seconds/)
      end

      it 'caps numbers, document size, depth, and calls' do
        expect_load_error('220.hz.saw * 123456789012345678901234567890', 1, /too large/)
        expect_load_error('220.hz.saw * 2 ** 100000', 1, /2 \*\* 100000 is too large/)
        expect_load_error("220.hz.saw#{' ' * 1_000_001}", nil, /bytes \(the limit is 1000000\)/)
        deep = "#{'(' * 2000}220.hz.saw#{')' * 2000}"
        expect_load_error(deep, 1, /nests deeper than 400 levels/)
        many = (['x = 220.hz.saw'] + ['x = x.softclip'] * 100 + ['x']).join("\n")
        expect_load_error(many, nil, /more than 50 calls/, limits: { calls: 50 })
        expect(io.load(many)).to be_a(MB::Sound::GraphNode)
      end

      it 'reads files only relative to the document' do
        expect_load_error("file_input('/etc/passwd')", 1, /only documents loaded from a file/)
        path = tmp_path('reads.mbg.rb')
        File.write(path, "file_input('/etc/passwd')")
        expect_load_error(path, 1, /files must be named relative to the document/)
        File.write(path, "file_input('../x.flac')")
        expect_load_error(path, 1, /relative to the document/)

        FileUtils.cp(audio_path, tmp_path('arp.flac'))
        File.write(path, "file_input('arp.flac')")
        g = io.load(path)
        expect(render(g, buffers: 4).first.abs.max).to be > 0.01
      ensure
        close_inputs(g) if g
      end

      # graph-io-3: before FileGuard, Wavetable['/abs/path'], tables named
      # by path in wavetable/phase_table/waveshape/KeyMap zones, and MIDI
      # file names given to Notes.new, synth, or tr808 opened any file
      [
        'Wavetable["%s"]',
        '440.hz.wavetable("%s")',
        '440.hz.wavetable(Wavetable["%s"])',
        '220.hz.saw.phase_table("%s")',
        '220.hz.saw.waveshape("%s")',
        '440.hz.wavetable(Wavetable::KeyMap.new({ (C1..C8) => "%s" }))',
        'Notes.new("%s").tone',
        'synth("%s") { |v| v.tone }',
        'tr808("%s")',
        '220.hz.saw.convolve("%s")',
        '220.hz.saw.convolve(Sample["%s"])',
      ].each do |pattern|
        it "keeps file names in #{pattern % 'x'} relative to the document" do
          opened = []
          allow(MB::Sound::FFMPEGInput).to receive(:new).and_wrap_original { |m, f, **kw| opened << f; m.call(f, **kw) }
          allow(File).to receive(:open).and_wrap_original { |m, f, *a, **kw, &b| opened << f; m.call(f, *a, **kw, &b) }

          expect_load_error(pattern % '/etc/hostname', 1, /only documents loaded from a file/)
          expect_load_error(pattern % '/etc/hostname', 1, /relative to the document/, base_dir: tmp_path('docs'))
          expect_load_error(pattern % '../x.mid', 1, /relative to the document/, base_dir: tmp_path('docs'))

          dir = File.dirname(tmp_path('docs/x'))
          FileUtils.mkdir_p(dir)
          # (a file outside the document's folder that exists everywhere:
          # macOS has no /etc/hostname, so a link to it led nowhere)
          File.write(tmp_path('outside.flac'), 'secret')
          File.symlink(tmp_path('outside.flac'), File.join(dir, 'link.flac'))
          expect_load_error(pattern % 'link.flac', 1, /link to outside the document's directory/, base_dir: dir)
          expect(opened.map(&:to_s).grep(%r{/etc/|\.\./|outside\.flac})).to eq([])
        end
      end

      it 'reads tables and MIDI files named relative to the document' do
        dir = File.dirname(tmp_path('docs/x'))
        FileUtils.mkdir_p(dir)
        FileUtils.cp(audio_path, File.join(dir, 'arp.flac'))
        FileUtils.cp(File.expand_path('../../../test_data/c_major.mid', __dir__), File.join(dir, 'c.mid'))
        expect(io.load('440.hz.wavetable("arp.flac")', base_dir: dir).table.name).to eq('arp.flac')
        expect(render(io.load('Notes.new("c.mid").tone.saw', base_dir: dir), buffers: 4).first.abs.max).to be > 0.1
      end

      it 'leaves file names from outside the document alone' do
        expect(io::FileGuard.resolve('/etc/hostname')).to eq('/etc/hostname')
        expect(io::FileGuard.resolve(audio_path.dup)).to eq(audio_path)
      end
    end

    it 'never uses eval, YAML, Marshal, send, or const_get outside TrustedCode' do
      files = Dir[File.expand_path('../../../../lib/mb/sound/graph_io{.rb,/*.rb}', __dir__)]
      expect(files.map { |f| File.basename(f) }).to include('graph_io.rb', 'loader.rb', 'registry.rb', 'document.rb', 'trusted_code.rb')
      files.each do |f|
        code = File.readlines(f).reject { |l| l.strip.start_with?('#') }.join
        # Symbols in Registry::FORBIDDEN are names, not calls
        code = code.gsub(/:(eval|instance_eval|class_eval|module_eval|send|__send__|const_get|binding)\b/, '')
        expect(code).not_to match(/YAML|Psych|Marshal|instance_eval|class_eval|module_eval|const_get|\b__send__\b/), f
        expect(code).not_to match(/(?<!public_)\bsend\(/), f
        if File.basename(f) == 'trusted_code.rb'
          expect(code.scan(/\beval[\s(]/).length).to eq(1)
        else
          expect(code).not_to match(/\beval[\s(]/), f
        end
      end
    end
  end

  describe 'presets' do
    around do |ex|
      old = ENV.to_h.slice('MB_SOUND_PRESETS', 'XDG_DATA_HOME')
      ENV['MB_SOUND_PRESETS'] = tmp_path('presets')
      ENV['XDG_DATA_HOME'] = tmp_path('xdg')
      ex.run
    ensure
      ENV.delete('MB_SOUND_PRESETS')
      ENV.delete('XDG_DATA_HOME')
      old.each { |k, v| ENV[k] = v }
    end

    it 'saves, lists, and loads presets with inputs and params as keywords' do
      graph = MB::Sound::GraphIO.load("inputs :input\nparam :mix, 0.25\ninput * mix", inputs: { input: 1.constant })
      path = nil
      expect { path = MB::Sound.save(:quarter, graph) }.to output(/Saved quarter to .*presets\/quarter\.mbg\.rb/).to_stdout
      expect(path).to eq(File.join(tmp_path('presets'), 'quarter.mbg.rb'))
      expect { expect(MB::Sound.save(:quarter, graph)).to be_nil }.to output(/Not saved: quarter exists .*save! :quarter, \.\.\. replaces it, bump: true saves :quarter_v2/).to_stderr
      expect { MB::Sound.save!(:quarter, graph) }.to output(/Saved quarter to .*\(replaced\)/).to_stdout

      names = nil
      expect { names = MB::Sound.presets }.to output(/quarter  \(inputs: input \(audio\); params: mix 0\.25\)/).to_stdout
      expect(names).to include(:quarter)
      expect(names - [:quarter]).to eq(io.presets[io.library_presets_dir]) # and mb-sound's own

      g = MB::Sound.preset(:quarter, input: 2.constant, mix: 0.5)
      expect(g.sample(4).to_a).to eq([1.0] * 4)
      expect { MB::Sound.preset(:quartr) }.to raise_error(io::LoadError, /no preset quartr \(did you mean quarter/)
    end

    it "doesn't save graphs it can't write" do
      graph = MB::Sound::ArrayInput.new(data: [Numo::SFloat[1, 2, 3]])
      expect { expect(MB::Sound.save(:nope, graph)).to be_nil }.to output(/Not saved: can't save this graph yet/).to_stderr
    end

    it 'saves to a project\'s presets/, else the user data directory' do
      ENV.delete('MB_SOUND_PRESETS')
      project = tmp_path('song')
      FileUtils.mkdir_p(File.join(project, 'verse'))
      File.write(File.join(project, 'Gemfile'), "source 'https://rubygems.org'\ngem 'mb-sound', github: 'mike-bourgeous/mb-sound'\n")
      expect(io.project_dir(File.join(project, 'verse'))).to eq(project)
      # (found from the working directory, which Dir.pwd names resolved: the
      # spec's temporary folder is behind a link, as macOS's is)
      Dir.chdir(File.join(project, 'verse')) { expect(io.presets_dir).to eq(File.join(File.realpath(project), 'presets')) }

      expect(io.project_dir(File.expand_path('../../..', __dir__))).to be_nil # the mb-sound checkout itself
      user = ENV.delete('MB_SOUND_USER_PRESETS') # (spec_helper's empty user shelf)
      begin
        Dir.chdir(tmp_path('')) { expect(io.presets_dir).to eq(File.join(tmp_path('xdg'), 'mb-sound', 'presets')) } unless RUBY_PLATFORM.include?('darwin')
      ensure
        ENV['MB_SOUND_USER_PRESETS'] = user
      end
    end

    it 'refuses preset names that are paths in disguise' do
      expect(io.target_path('../x')).to eq(File.expand_path('../x.mbg.rb')) # a path: saved where it says
      expect { io.target_path('.hidden') }.to raise_error(ArgumentError, /preset names are words/)
    end
  end
end

require_relative '../../../../support/ui_helpers'

# Note 15 (the maintainer, 2026-10-31): "Every parameter should be
# editable in the sound design inspector".  The editability guard
# (editability-1): every param the inspector shows on every shipped
# instrument preset and on the tr909 and tr808 kits is a knob, a bind away
# from one (its Bind has a line; a sample of those lines is test-built,
# Arrangement#bind_probe, so an offered line that a knob can't follow
# fails here), driven by a node, a count (read-only by the maintainer's
# choice), or a gap of a kind listed below with its reason.  A new gap
# fails, naming the preset, row, param, and the reason the inspector gives.
RSpec.describe('Inspector editability (Note 15)', :aggregate_failures) do
  let(:inspect) { MB::Sound::UI::Inspect }
  let(:lb) { MB::Sound::Arrangement::LiteralBinding }

  EDIT_ENTRIES = MB::Sound::Library.index.entries(kind: :instrument).select { |e| e.location.to_s.include?('/presets/') }.map(&:name)
  EDIT_CLIP = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop
  EDIT_BEAT = MB::Sound.seq(*(35..81).to_a).n16.loop # (every GM drum note: any kit's voices)

  # Kinds of gaps left for later pieces of the maintainer's option 2
  # ("library code takes params"), by the reason the inspector gives.
  GAP_KINDS = {
    # A drum voice's own nodes (an 808 hat's bandpass): the voice's
    # settings are its row's, bindable; the numbers inside its code aren't
    # settings yet.
    kit_internals: ->(_preset, reason) { reason.match?(/\A\w+: set inside the \w+ [\w ]+'s code; its settings are the \w+ row's \(/) },
    # SQ-80 presets build their voices in library code (MB::Sound::SQ80);
    # their params are knobs, their other numbers wait for the SQ-80 work
    # (banned from demos until the maintainer lifts it).
    sq80: ->(preset, reason) { preset.to_s.start_with?('sq80_') && reason.match?(/is fixed in the sq80_\w+ preset/) },
  }.freeze

  # Single gaps, by [preset, row, param], with why.
  KNOWN = {
    # Notes#lfo's offset (`v.lfo(2.bars, depth: 0.8)`): an internal of
    # the voice lfo, not one of its keywords; and its own phase.
    [:dnb_neuro, 'lfo', :constant] => 'Notes#lfo internals', [:dnb_reese, 'lfo', :constant] => 'Notes#lfo internals',
    [:funk_talkbox, 'lfo', :constant] => 'Notes#lfo internals',
    [:dnb_neuro, 'phasor', :phase] => 'Notes#lfo internals',
    [:foghorn, 'lfo', :constant] => 'Notes#lfo internals', [:wobble_bass, 'lfo', :constant] => 'Notes#lfo internals',
    [:chord_riser, 'lfo', :constant] => 'Notes#lfo internals', [:dub_siren, 'lfo', :constant] => 'Notes#lfo internals',
    [:neon_poly, 'lfo', :constant] => 'Notes#lfo internals', [:tension_pulse, 'lfo', :constant] => 'Notes#lfo internals',
    [:tidal_pad, 'lfo', :constant] => 'Notes#lfo internals', [:overtone_dance, 'lfo', :constant] => 'Notes#lfo internals',
    # Tone#sync's master phasor, and unison copies' phases (random per copy
    # by design).
    [:sync_lead, 'phasor', :phase] => 'sync master internals',
    [:supersaw, 'ramp', :phase] => 'unison copy phases', [:velvet_keys, 'ramp', :phase] => 'unison copy phases',
    [:brass_section, 'ramp', :phase] => 'unison copy phases', [:short_strings, 'ramp', :phase] => 'unison copy phases',
    # The mix of a unison and the quality of a one-pole, which the calls
    # that made them don't take.
    [:brass_section, 'unison', :mix] => 'unison mix internals', [:short_strings, 'unison', :mix] => 'unison mix internals',
    [:chip_lead, 'lowpass1p', :quality] => 'one-pole quality internals',
    # The house organ: its click's noise goes through hp1, which takes no quality.
    [:house_organ, 'highpass1p', :quality] => 'one-pole quality internals',
  }.freeze

  # One bind line test-built per preset (each a full patch build, about
  # 0.2-0.7 s), of half the presets, others each run (SweepSample; rake
  # spec:sweeps builds ten of each).
  def pick(name, lines)
    random = Random.new(SweepSample::SEED * 1000 + name.to_s.sum)
    lines.sample(SweepSample::WHOLE ? 10 : random.rand(2), random: random)
  end

  # [[preset, row, param, reason], ...] of the gaps in track :t's
  # inspector, and the bind lines probed that failed.
  def gaps(session, name)
    g = inspect::Gatherer.new
    info = g.call(session, { track: :t, node: nil })
    voices = info.voices.empty? ? [nil] : info.voices
    out = []
    lines = []
    seen = {}
    voices.each do |voice|
      g.call(session, { track: :t, node: nil, voice: voice }).shown.each do |i|
        n = g.call(session, { track: :t, node: i, voice: voice }).nodes[i] or next
        n.params.values.each do |pname, v|
          next if n.section && v.value.nil? && MB::Sound::UI::Panes::Inspector::NOTE_PARAMS.include?(pname)
          next if seen[[n.section, n.label, n.voice, pname]]
          seen[[n.section, n.label, n.voice, pname]] = true
          next if n.knob_of(pname)
          next unless v.detail == inspect::LITERAL || (v.detail.nil? && v.value.is_a?(Numeric))
          next if lb.count?(pname, v.value)
          b = n.binds&.[](pname)
          if b&.line
            lines << b.line
            # (take-friction-2: an offered knob must be free, or at the
            # literal's value, else bind refuses it and the inspector's
            # turns move a knob nothing reads)
            k = session.knobs[b.knob]
            if k && b.default && (k.value - MB::Sound::Param.magnitude(b.default.default).to_f).abs > 1e-9 * [1.0, k.value.abs].max
              out << [name, n.label, pname, "offers knob #{b.knob.inspect}, which is at #{k.value}"]
            end
            next
          end
          reason = b&.reason || 'no bind offered'
          next if GAP_KINDS.any? { |_, ok| ok.(name, reason) } || KNOWN.key?([name, n.label, pname])
          out << [name, n.label, pname, reason]
        end
      end
    end
    [out, lines]
  end

  # Test-builds bind +line+ on track :t, returning nil or the error.
  def probe(session, line)
    # (a call named like one of bind's options in braces: `{ at: :frequency }`)
    m = line.match(/\Abind :t, (?:\{ )?(?:(\w+): :(\w+)|:(\w+))(?: \})?(?:, nth: (\d+))?(?:, as: :"([^"]+)")?\z/) or return "unparsed: #{line}"
    roots = inspect.roots(session.ui_graphs[:t])
    t = m[3] ? lb.find_document(roots, m[3].to_sym) : lb.find(roots, m[1].to_sym, m[2].to_sym, m[4].to_i)
    kname = m[5] ? m[5].to_sym : lb.knob_name(:t, t, roots).first
    got = session.arrangement.bind_probe(:t, session.arrangement.tracks[:t], t, kname, MB::Sound::Param.for_value(t.param, t.value, lb.kit_range(t), method: t.call_name))
    got.is_a?(Exception) ? "#{line}: #{got.message}" : nil
  end

  # The knob row guard (sd-ux-fixes-1, the review's #14: breath_vowel's
  # breath and hold sat on the saw's row, vibrato on the filter bank's,
  # and the bank's unnamed param_1 was the default pick).  Every knob that
  # joins a row through hidden arithmetic (Classify.attach_knobs) must
  # drive the row: the row's nodes are downstream of the knob's reader, or
  # meet its path at a multiplier as the signal it scales.  Returns
  # problems as [row, knob].
  def knob_row_problems(session)
    roots = inspect.roots(session.ui_graphs[:t])
    w = inspect.walk(roots)
    users = Hash.new { |h, k| h[k] = [] }
    sources = {}.compare_by_identity
    cls = MB::Sound::UI::Inspect::Classify
    cls.send(:walk, roots).each do |n|
      ins = cls.send(:ins, n).map(&:last)
      sources[n] = ins
      ins.each { |x| users[x.__id__] << n }
    end
    upstream = ->(starts) {
      seen = {}.compare_by_identity
      q = starts.dup
      until q.empty?
        m = q.shift
        next if seen[m]
        seen[m] = true
        q.concat(sources[m] || [])
      end
      seen
    }
    out = []
    w[:extras].each_with_index do |extras, i|
      row = w[:groups][i]
      extras.each do |leaf, rd|
        down = {}.compare_by_identity
        q = [rd]
        until q.empty?
          m = q.shift
          next if down[m]
          down[m] = true
          q.concat(users[m.__id__])
        end
        next if row.any? { |x| down[x] }
        scaled = down.keys.any? { |m|
          # (a Multiplier scaling the row's signal, or a Strip whose level
          # on the row's wire scales it: every track's sums have levels,
          # cells since live knobs M3b, the tine pianos' sines into theirs)
          (m.is_a?(MB::Sound::GraphNode::Multiplier) || m.is_a?(MB::Sound::GraphNode::Strip)) &&
            (u = upstream.((sources[m] || []).reject { |x| down[x] })) && row.any? { |x| u[x] }
        }
        out << [w[:nodes][i].label, leaf] unless scaled
      end
    end
    out
  end

  # The default stop of the inspector's sections view for track :t, as
  # [kind, name].
  def default_stop(session)
    info = inspect::Gatherer.new.call(session, { track: :t, node: nil })
    pane = MB::Sound::UI.panes.fetch(:inspector)
    st = {}
    list = pane.send(:pick_list, st, info)
    return nil if list.empty?
    e = list[pane.send(:stop_index, st, info, list)]
    [e[0], e[1]]
  end

  STALE_PARAMS = %i[attack decay sustain release cutoff resonance quality frequency phase].freeze

  def check(name, &build)
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    MB::Sound::Session.with_context(session: session, &build)
    2.times { session.process_buffer }
    # Knobs of common param names that nothing reads, at a value no
    # literal has (an earlier patch's knobs, turned since; take-friction-2)
    STALE_PARAMS.each { |pn| (kn = :"t/#{pn}") && !session.knobs.key?(kn) && session.knob(kn, 0.123457) }
    expect(knob_row_problems(session)).to eq([]), "#{name}: knobs on rows they don't drive"
    stop = default_stop(session)
    expect(stop&.last.to_s).not_to match(/\Aparam_\d+\z/), "#{name}: an unnamed param is the default pick (#{stop.inspect})"
    found, lines = gaps(session, name)
    expect(found).to eq([]), "#{name}: #{found.length} params the inspector shows but can't edit:\n#{found.map(&:inspect).join("\n")}"
    picks = pick(name, lines)
    expect(picks.filter_map { |l| probe(session, l) }).to eq([]), name.to_s
  ensure
    session&.close
    MB::Sound.rewind
  end

  it 'covers the shipped presets and kits' do
    expect(EDIT_ENTRIES).to include(:tine_piano, :tine_crunch, :dnb_reese, :dnb_drums, :init)
  end

  %i[tr909 tr808].each do |kit|
    it "edits every param of the #{kit} kit or lists the gap" do
      check(kit) do
        MB::Sound.instance_exec(kit) { |k| track(:t) { |c| send(k, c) } }
        MB::Sound.bg(:t, EDIT_BEAT)
      end
    end
  end

  # kit-live-1 (the maintainer's "Yes, live kit knobs", 2026-11-02):
  # every voice setting of the kits binds as a live knob, one the playing
  # kit follows (sweeps, follows, MIDI), never a build knob a turn
  # rebuilds the kit for: the kit is given the knob and reads it as a node.
  # A dozen settings' binds of each kit are test-built every run, all in rake
  # spec:sweeps (Arrangement#bind_probe; SweepSample), so a voice
  # that reads a setting once while building (a number in Ruby
  # arithmetic, an Integer count) fails here, naming the voice and setting.
  EDIT_KITS = {
    tr909: ->(c) { MB::Sound.tr909(c) },
    tr808: ->(c) { MB::Sound.tr808(c) },
    dnb_drums: :dnb_drums, funk_kit: :funk_kit, funk_perc: :funk_perc, jungle_perc: :jungle_perc, fit909_kick: :fit909_kick, dnb_kick: :dnb_kick,
    modeled: :modeled,
    machine: ->(c) { MB::Sound.kit(c) { voice(:kick, tune: 48, decay: 0.4) { |h| h.body(h.tune, decay: h.decay) + h.click(0.3) }; tr909 :snare, :clap; tr808 :cowbell, :closed_hat } },
  }.freeze

  EDIT_KITS.each_with_index do |(kname, patch), at|
    it "binds every voice setting of the #{kname} kit as a live knob", :swept do
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      MB::Sound::Session.with_context(session: session) do
        patch.is_a?(Symbol) ? MB::Sound.track(:t, patch) : MB::Sound.track(:t, &patch)
        MB::Sound.bg(:t, EDIT_BEAT)
      end
      2.times { session.process_buffer }
      roots = inspect.roots(session.ui_graphs[:t])
      all = lb.nodes(roots) # (walked once, as the inspector does: LiteralBinding.keys_of keeps its keys per list)
      kit = all.find { |n| n.is_a?(MB::Sound::Drums::Kit) }
      expect(kit).not_to be_nil
      checked = 0
      refused = []
      settings = kit.voices.flat_map { |vname, voice| voice.param_info.keys.map { |setting| [vname, voice, setting] } }
      probed = SweepSample.take(settings, 12, at).to_h { |vname, _, setting| [[vname, setting], true] }
      settings.each do |vname, voice, setting|
        v = voice.knobs[setting]
        if v.is_a?(MB::Sound::GraphNode::Knob) && v.name == :"t/#{vname}/#{setting}"
          # (a drum machine entry's track has a live knob per setting
          # already, :"t/kick/decay"; kit-tune-1)
          checked += 1
          refused << [vname, setting, 'a build knob'] if session.arrangement.build_knob?(v.name)
          next
        end
        next unless lb.literal?(v)
        next checked += 1 unless probed[[vname, setting]]
        t = lb.target(roots, kit, :"#{vname}_#{setting}", all: all)
        knob = lb.knob_name(:t, t, roots, all: all).first
        got = session.arrangement.bind_probe(:t, session.arrangement.tracks[:t], t, knob, MB::Sound::Param.for_value(t.param, t.value, lb.kit_range(t), method: t.call_name))
        checked += 1
        refused << [vname, setting, got.is_a?(Exception) ? got.message : 'a build knob'] if got.is_a?(Exception) || got.build?
      end
      expect(checked).to be > (kit.voices.length == 1 ? 7 : 10) # (the fitted kick: one voice, eight settings)
      expect(refused).to eq([]), "#{kname}: voice settings that aren't live knobs:\n#{refused.map(&:inspect).join("\n")}"
    ensure
      session&.close
      MB::Sound.rewind
    end
  end

  # gen-knobs-1: a library generator's steering params are its track's
  # knobs (:"t/energy"), shown on the notes row as knob params (never loose
  # knobs), for every shipped generator that has them.
  it 'shows every shipped generator\'s track knobs as knob params of its notes row' do
    gens = MB::Sound::Library::Generators
    entries = MB::Sound::L.gen.entries.reject { |e| gens.knob_params(e).empty? }
    expect(entries.length).to be >= 6
    entries.each do |e|
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      MB::Sound::Session.with_context(session: session) do
        MB::Sound.track(:t, e)
        MB::Sound.bg(:t, on: :now)
      end
      2.times { session.process_buffer }
      info = inspect::Gatherer.new.call(session, { track: :t, node: nil })
      row = info.nodes.find { |n| n.what == 'notes' }
      expect(row&.label).to eq(e.name.to_s)
      knobs = gens.knob_params(e).map { |p| :"t/#{p}" }
      expect(gens.knob_params(e).map { |p| row&.knob_of(p) }).to eq(knobs), e.name.to_s
      expect(info.loose & knobs).to eq([]), e.name.to_s
    ensure
      session&.close
      MB::Sound.rewind
    end
  end

  # (written out as two highpasses, each had a cutoff of its own, so a turn
  # moved one of them and the crossover went soft: review of library-pack-1.
  # A live cell of the effect's own since live knobs, so there is no line
  # to offer: both highpasses follow the one cell)
  it 'turns the whole of a mono_below\'s crossover with one knob' do
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.track(:t) { |c| c.synth(voices: 1) { |v| v.hz.unison(2, detune: 0.1, spread: 1).saw * v.amp_env }.mono_below(130) }
      MB::Sound.bg(:t, EDIT_CLIP)
    end
    2.times { session.process_buffer }
    entries = inspect::Gatherer.new.call(session, { track: :t }).nodes.flat_map(&:entries)
    expect(entries.select { |e| e.value == 130 }.map { |e| [e.name, e.state] }).to eq([[:"t/mono_below/frequency", :live]])
    filters = inspect::Classify.send(:walk, inspect.roots(session.ui_graphs[:t])).select { |n| n.is_a?(MB::Sound::Filter::SampleWrapper) }
    expect(filters.length).to eq(2)
    MB::Sound::Session.with_context(session: session) { MB::Sound.turn(:"t/mono_below/frequency", 260, on: :now) }
    20.times { session.process_buffer }
    expect(filters.map { |f| f.preview_data[:cutoff] }).to all(be_within(0.01).of(260))
  ensure
    session&.close
    MB::Sound.rewind
  end

  EDIT_ENTRIES.each do |name|
    it "edits every param of #{name} or lists the gap", :swept do
      # (drum kits take drum notes: a kit raises SourceMismatch on the
      # melodic clip, and the track is made again on every GM drum note;
      # before fuzz-fixes-2 every preset was built once more first to find
      # out)
      source = EDIT_CLIP
      begin
        check(name) do
          MB::Sound.track(:t, name)
          MB::Sound.bg(:t, source)
        end
      rescue MB::Sound::GraphIO::LoadError => err
        raise unless err.message.include?('SourceMismatch') && source.equal?(EDIT_CLIP)

        source = EDIT_BEAT
        retry
      end
    end
  end
end

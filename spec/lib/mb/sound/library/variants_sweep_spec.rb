# Live knobs M1b's guard "entries' paths resolve" (plan.md section 5): every
# path a library entry's `with` can name reaches a parameter when the entry
# plays on a track, and naming each at the value it already has plays the
# same samples (a with is the entry's definition, not a second sound).  The
# paths are the entry's panel (its params: the track's knobs) and the
# nodes its code names (`.named('filter')`), the only paths saved text
# uses (plan.md section 1).  A shipped entry that stops naming a node a
# saved `with` names fails here first.
#
# The quick tier runs a few entries of each kind; the slow tier (SLOW=1)
# every shipped instrument and kit.
RSpec.describe('with on every library entry: its paths resolve', :aggregate_failures) do
  VARIANT_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop
  VARIANT_GRID = MB::Sound.grid(16, kick: 'x...x...', snare: '....x...', closed_hat: 'x.x.x.x.').loop
  VARIANT_KICK = MB::Sound.grid(16, kick: 'x...x...').loop # (a kit of one drum: fit909_kick)

  # Entries the quick tier covers: a graph document with a named node, a
  # genre patch, a struck instrument, the melodic 808, and two kits.
  VARIANT_QUICK = %i[init house_bass acid bar tr909 tr808].freeze

  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    MB::Sound.rewind
  end

  # [entry, every path its with can name as { path => value now }] after
  # +entry+ plays on a designed track (named nodes are cells there).
  def paths_of(entry)
    s = session
    run(s, entry, nil, design: true)
    c = s.container?(:x)
    out = {}
    c.entries.each_value do |e|
      k = e.knob or next
      cell = k.cell or next
      next unless cell.container.equal?(c) && %i[panel named].include?(cell.kind)
      next unless k.latest_value.is_a?(Numeric)
      out[k.name.to_s.delete_prefix('x/')] = k.latest_value
    end
    s.close
    out
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false, buffer_size: 800)
  end

  # Plays +entry+ on track :x for 30 buffers; returns its left channel.
  def run(s, entry, _with, design: false)
    clip = entry.kind == :kit ? (entry.params.keys.any? { |k| k.to_s.start_with?('snare/') } ? VARIANT_GRID : VARIANT_KICK) : VARIANT_RIFF
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:x, clip, entry)
      MB::Sound.design(:x) if design
      MB::Sound.bg(:x, clip)
    end
    30.times { s.process_buffer }
    Numo::DFloat.cast(s.output.captured[0])
  end

  # The settings Hash naming every path of +paths+ ({ "filter/drive" =>
  # v } as { filter: { drive: v } }); a cable into a parameter that has a
  # value beside it by its path ({ gain: 1, 'gain/lfo.amount': v }).
  def nest(paths)
    paths.sort_by { |path, _| path.count('/') }.each_with_object({}) do |(path, v), h|
      *nodes, leaf = path.split('/')
      at = h
      at = (at[nodes.shift.to_sym] ||= {}) while !nodes.empty? && !at[nodes.first.to_sym].is_a?(Numeric)
      at[[*nodes, leaf].join('/').to_sym] = v
    end
  end

  def self.entries(quick)
    all = MB::Sound::Library.index.entries.select { |e| %i[instrument kit].include?(e.kind) && e.shelf.shipped? && e.builder }
    all = all.reject { |e| e.family == :sq80 || e.name.to_s.start_with?('sq80') } # (the SQ-80 patches stay out of demos and sweeps for now)
    quick ? all.select { |e| VARIANT_QUICK.include?(e.name) } : all
  end

  [[true, {}], [false, { slow: true }]].each do |quick, tags|
    describe(quick ? 'a few entries' : 'every shipped instrument and kit', **tags) do
      rows = entries(quick).uniq(&:name)
      SweepSample.rows(rows, daily: quick ? rows.length : 0, full: 40) do |entry, _i, tier|
        it "#{entry.head_path}: with names its panel and named nodes, playing as the entry", **tier do
          begin
            paths = paths_of(entry)
          rescue MB::Sound::Arrangement::PatchCheck::PatchError => e
            raise unless e.message.include?('SourceMismatch')
            skip "#{entry.head_path} plays drum voices a note clip can't reach"
          end
          expect(paths).not_to be_empty if quick
          plain = run(session, entry, nil)
          variant = entry.with(**nest(paths))
          s = session
          with = run(s, variant, nil)
          expect((with - plain).abs.max).to eq(0.0), "#{entry.head_path}.with(...) plays as the entry"
          # (each named path is a cell at its value on an undesigned track)
          paths.each do |p, v|
            k = s.knob_named(:"x/#{p}") || s.param_knob(:"x/#{p}")
            expect(k.cell&.defined).to be_within(1e-9 * [v.abs, 1].max).of(v), "x/#{p}"
          end
          s.close
        end
      end
    end
  end
end

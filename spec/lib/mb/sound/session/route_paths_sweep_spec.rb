# The guard over K40 (knobs fixes 3: inner paths route from names): every
# shipped instrument and kit, played on a track (as a script builds it) with
# every inner cell turned, saved as a set and loaded in a fresh session (as
# its document builds it), names every cell alike: the same paths, each at
# the code's number it was saved against (no line listed as a mismatch),
# each holding the value it was turned to.  A kit names a voice's cells
# alike whichever voices a scene builds.
#
# The quick tier runs a few entries; the slow tier (SLOW=1) a sample of every
# shipped instrument and kit, rake spec:sweeps all of them (SweepSample).
RSpec.describe('route paths: every library entry names its cells alike by script and by document', :aggregate_failures) do
  ROUTE_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop.named(:riff)
  ROUTE_GRID = MB::Sound.grid(16, kick: 'x...x...', snare: '....x...', closed_hat: 'x.x.x.x.').loop.named(:beat)
  ROUTE_KICK = MB::Sound.grid(16, kick: 'x...x...').loop.named(:beat)

  # Entries the quick tier covers: a graph document with named nodes, a
  # genre patch, a struck instrument, and two kits.
  ROUTE_QUICK = %i[init house_bass acid bar tr909 tr808].freeze

  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
  end

  after { MB::Sound.rewind }

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2)
  end

  def clip_for(entry)
    return ROUTE_RIFF unless entry.kind == :kit
    entry.params.keys.any? { |k| k.to_s.start_with?('snare/') } ? ROUTE_GRID : ROUTE_KICK
  end

  # { path => [written, value] } of track :x's inner cells.
  def cells(s)
    c = s.container?(:x)
    c.entries.each_with_object({}) { |(p, e), h|
      k = e.knob
      next unless k&.cell&.literal? && k.cell.container.equal?(c) && k.cell.written.is_a?(Numeric)
      h[p.to_s] = [k.cell.written, k.latest_value]
    }
  end

  def self.entries(quick)
    all = MB::Sound::Library.index.entries.select { |e| %i[instrument kit].include?(e.kind) && e.shelf.shipped? && e.builder }
    all = all.reject { |e| e.family == :sq80 || e.name.to_s.start_with?('sq80') } # (the SQ-80 patches stay out of demos and sweeps for now)
    quick ? all.select { |e| ROUTE_QUICK.include?(e.name) } : all
  end

  # The paths of +s+'s cells that are also the ending of a longer path
  # (`env/attack` beside `lp4/cutoff/env/attack`).
  def clashing(s)
    all = s.container?(:x).entries.keys.map(&:to_s)
    cells(s).keys.select { |p| all.any? { |q| q.end_with?("/#{p}") } }
  end

  [[true, {}], [false, { slow: true }]].each do |quick, tags|
    describe(quick ? 'a few entries' : 'every shipped instrument and kit', **tags) do
      rows = entries(quick).uniq(&:name).product([0.37, 0.63])
      SweepSample.rows(rows, daily: quick ? rows.length : 0, full: 40) do |(entry, at), _i, tier|
        it "#{entry.head_path}: by script and by document, turned to #{at}", **tier do
          clip = clip_for(entry)
          s = session
          begin
            MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, clip, entry); MB::Sound.bg(:x, clip) }
            8.times { s.process_buffer }
          rescue MB::Sound::Arrangement::PatchCheck::PatchError => e
            raise unless e.message.include?('SourceMismatch')
            skip "#{entry.head_path} plays drum voices a note clip can't reach"
          end
          script = cells(s)
          # (every cell turned to +at+ of its range, or held at the code's
          # number where its range is one point)
          turned = {}
          MB::Sound::Session.with_context(session: s) do
            script.each_key do |p|
              k = s.knob_named(:"x/#{p}")
              v = k.spec.value(at) rescue next
              next unless v.is_a?(Numeric) && v.finite?
              begin
                s.turn(k.name, v, smooth: 0)
              rescue MB::Sound::Param::Error
                s.turn(k.name, 5.n16, smooth: 0) # (a tempo-length time takes lengths)
                v = 5 / 16.0
              end
              turned[p] = k.stepped_value(k.spec.clamp(v))
            end
          end
          4.times { s.process_buffer }
          text = MB::Sound::GraphIO.dump(s.arrangement, name: 'route_sweep')
          s.close

          l = session
          MB::Sound::Session.with_context(session: l) { MB::Sound::GraphIO.load(text, session: l) }
          MB::Sound::Session.with_context(session: l) { MB::Sound.bg(:x, clip) }
          8.times { l.process_buffer }
          loaded = cells(l)
          expect(l.container?(:x).mismatches.map(&:to_s)).to eq([]), entry.head_path
          expect(loaded.keys.sort).to eq(script.keys.sort), entry.head_path
          loaded.each do |p, (w, v)|
            next unless script.key?(p)
            expect(w).to be_within(1e-9 * [w.abs, 1].max).of(script[p][0]), "#{entry.head_path} x/#{p} written"
            expect(v).to be_within(1e-6 * [v.abs, 1].max).of(turned[p]), "#{entry.head_path} x/#{p} value" if turned.key?(p)
          end
          l.close
        end
      end

      instruments = entries(quick).uniq(&:name).reject { |e| e.kind == :kit }

      # (with every cell turned, above, both routes are printed; turned
      # alone, the short one must still load as itself: train 127)
      it 'a path that ends a longer one, turned alone, loads as itself' do
        found = 0
        SweepSample.take(instruments, quick ? 99 : 25).each do |entry|
          s = session
          begin
            MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, ROUTE_RIFF, entry); MB::Sound.bg(:x, ROUTE_RIFF) }
          rescue MB::Sound::Arrangement::PatchCheck::PatchError => e
            raise unless e.message.include?('SourceMismatch')
            next
          end
          4.times { s.process_buffer }
          paths = clashing(s)
          next s.close if paths.empty?
          MB::Sound::Session.with_context(session: s) do
            paths.each do |p|
              k = s.knob_named(:"x/#{p}")
              s.turn(k.name, k.spec.value(0.37), smooth: 0)
              found += 1
            rescue MB::Sound::Param::Error
              s.turn(k.name, 5.n16, smooth: 0) # (a tempo-length time takes lengths)
              found += 1
            end
          end
          2.times { s.process_buffer }
          want = cells(s)
          text = MB::Sound::GraphIO.dump(s.arrangement, name: 'route_sweep')
          s.close
          l = session
          MB::Sound::Session.with_context(session: l) { MB::Sound::GraphIO.load(text, session: l); MB::Sound.bg(:x, ROUTE_RIFF) }
          4.times { l.process_buffer }
          got = cells(l)
          expect(l.container?(:x).mismatches.map(&:to_s)).to eq([]), entry.head_path
          want.each { |p, (_, v)| expect(got.fetch(p)[1]).to be_within(1e-6 * [v.abs, 1].max).of(v), "#{entry.head_path} x/#{p}" }
          l.close
        end
        expect(found).to be > (quick || !SweepSample::WHOLE ? 2 : 15)
      end

      entries(quick).select { |e| e.kind == :kit && e.params.keys.any? { |k| k.to_s.start_with?('snare/') } }.uniq(&:name).each do |entry|
        it "#{entry.head_path}: the kick's cells alike whether a scene builds the kick alone or more voices" do
          one = session
          MB::Sound::Session.with_context(session: one) { MB::Sound.track(:x, ROUTE_KICK, entry); MB::Sound.bg(:x, ROUTE_KICK) }
          8.times { one.process_buffer }
          kick = cells(one).transform_values(&:first)
          one.close
          all = session
          MB::Sound::Session.with_context(session: all) { MB::Sound.track(:x, ROUTE_GRID, entry); MB::Sound.bg(:x, ROUTE_GRID) }
          8.times { all.process_buffer }
          more = cells(all).transform_values(&:first)
          all.close
          expect(kick).not_to be_empty
          expect(more.slice(*kick.keys)).to eq(kick), entry.head_path
        end
      end
    end
  end

  # Shipped sets built by their scripts and by their printed documents
  # (review 2 of K40, finding 7: night_bus, tunnel_vision, and n109 were the
  # bugs; the entries above only rebuild the same builder): every inner
  # cell path both builds made names a node whose code wrote the same
  # number, and a path one build made alone is under a voice or node the
  # other didn't build (a kit builds the voices its clip plays).
  describe 'shipped sets by script and by document' do
    def set_cells(build)
      MB::Sound.rewind
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2,
                                 transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      MB::Sound.seed(3)
      f = MB::Sound::Session.with_context(session: s) { build.call(s) }
      MB::Sound::Session.with_context(session: s) { MB::Sound.play_form(f, warm_up: false) }
      8.times { s.process_buffer(800) }
      s.arrangement.tracks.keys.to_h { |t|
        c = s.container?(t)
        cells = c ? c.entries.each_with_object({}) { |(p, e), h|
          k = e.knob
          h[p.to_s] = k.cell.written if k&.cell&.literal? && k.cell.container.equal?(c) && k.cell.written.is_a?(Numeric)
        } : {}
        [t, cells]
      }
    ensure
      s&.close
    end

    require File.expand_path('../../../../../bin/save_presets.rb', __dir__)
    SweepSample.rows(MB::Sound::LIBRARY_PRESET_SETS.to_a, daily: 0, full: 1) do |(name, (script, setup, form, form_options, _)), _i, tier|
      it "#{name}: the same cells on the same nodes", **(name == :night_bus ? { swept: true } : tier) do
        require File.expand_path("../../../../../#{script}", __dir__)
        file = MB::Sound.library_preset_file(MB::Sound::GraphIO.library_presets_dir, name)
        direct = set_cells(->(_s) { MB::Sound.public_send(setup); MB::Sound.public_send(form, **form_options) })
        loaded = set_cells(->(s) { MB::Sound::GraphIO.load(file, session: s).form })
        expect(loaded.keys).to eq(direct.keys)
        expect(direct.values.sum(&:length)).to be > 20
        direct.each do |t, a|
          b = loaded[t]
          (a.keys & b.keys).each { |p| expect(b[p]).to be_within(1e-9 * [a[p].abs, 1].max).of(a[p]), "#{name} #{t}/#{p}" }
          [[a, b, 'script'], [b, a, 'document']].each do |x, y, only|
            (x.keys - y.keys).each do |p|
              head = p.split('/').first
              expect(y.keys.none? { |q| q.split('/').first == head }).to eq(true), "#{name} #{t}/#{p}: only the #{only}'s build has it"
            end
          end
        end
      end
    end
  end
end

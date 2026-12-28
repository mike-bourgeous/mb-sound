require_relative 'first_touch'

module MB
  module Sound
    module UI
      module Inspect
        # Where each control of a track belongs: one table every view and
        # device reads (the inspector's order and column numbers, a control
        # surface's DESIGN pages, a keyboard's sliders and knobs), so the
        # same parameter is in the same place everywhere (live knobs M5, the
        # thin layout; the maintainer, 2026-12-20: "Muscle memory is
        # important, so the inspector layout and page layouts need some
        # degree of consistency of control ordering and grouping").
        #
        # A section (Inspect::SECTIONS) has pages of eight columns.  A few
        # columns have a meaning that every sound shares:
        #
        # - ENV, AMP's first page: the amp envelope's attack, decay,
        #   sustain, release on 5-8, another envelope's (SECOND: pitch,
        #   then mod) on 1-4;
        # - FILTER's first page: the main filter's cutoff and resonance on
        #   1-2, the filter envelope's attack, decay, sustain, release on
        #   5-8, under the same fingers as the amp's (the maintainer,
        #   2026-12-23: "filter env is on amp page; this is wrong");
        # - a kit: a page a drum voice on SOURCE, each voice on the key it
        #   has in every kit (SEATS), its tune, decay, and level on 1-3; the
        #   voices' inner numbers on pages after all of those, then a page
        #   for what several voices share (METAL, an 808's hats' and
        #   cymbal's oscillators);
        # - a drawn curve (Curve::Handles): pages of its own after its section's
        #   front ones, its points on the columns: their heights on the faders,
        #   and above each the joint to the next point; then pages with their
        #   places in x on the faders.
        #
        # The rest of a section fills its free columns in the inspector's
        # order (a relevance of 1 first, oscillator phases last), ENV's
        # never, 5-8 of FILTER's first page only in a sound without a
        # filter envelope: an empty column with a meaning stays empty.  First the
        # panel's knobs and the main settings of what the sound is made of
        # (Settings::MAIN: a filter's resonance, a unison's detune), then,
        # from the next page on, everything else inside it (detail,
        # Entries::DETAIL).  A drum voice's page is its own settings; every
        # inner number of it is detail.  A knob that feeds two of the columns
        # above is on both.  Columns hold only what turns.
        #
        # A place is kept for as long as the Session lasts (Memory): a
        # setting that comes back after a rebuild has the column it had, a
        # new one goes after the others, one that is gone leaves its column
        # empty.  So while the track lasts a kept place wins over the panel's
        # knobs first: his hands know it.  Nothing of it is saved: a set
        # loaded, like any sound built fresh, is laid out by the rule.
        #
        # Built from the inspector's rows and entries (Gatherer#call); the
        # rules that find a meaning are here alone, so that declarations of
        # what a parameter is for can replace them one by one (.build is
        # their only caller).
        module Slots
          COLUMNS = 8

          NO_PAGES = [].freeze

          # Where a setting on no column sorts (NodeInfo#columns' [page,
          # column]): after the others.
          NO_COLUMN = [Float::INFINITY, 0].freeze

          # One control on a column: +name+ its knob (or the one its first
          # touch makes), +id+ its Entry's id (nil for a knob on no row),
          # +label+ what the column says.
          Slot = Data.define(:name, :id, :label)

          # A page of a section: +title+ ("ENV", "FILTER 2", "KICK"), +voice+
          # a kit's drum voice and +seat+ its key (1-16; else nil: a page's
          # key is its number), +slots+ eight Slots or nils, +detail+ true for
          # a page behind the front ones (nothing but detail on it), +part+
          # what several of a kit's voices share (:metal, else nil) and
          # +drums+ those that play it now, +nth+ which of its drum's, its
          # part's, its curve's, or else its section's pages it is, from 0.
          # +curve+: the drawn curve whose points it has (their path,
          # :"bass/wavetable/wave"), and +encoders+ the eight Slots its encoders
          # turn instead of the columns' own (nil: the same).
          Page = Data.define(:title, :seat, :voice, :slots, :detail, :part, :drums, :nth, :curve, :encoders) do
            def initialize(detail: false, part: nil, drums: NO_PAGES, curve: nil, encoders: nil, **) = super

            def empty? = slots.none?

            # Whose page it is, if not its section's.
            def whose = voice || part || curve

            # The column (1-8) of knob +name+, or nil.
            def column(name) = (i = slots.index { |s| s && s.name == name }) && i + 1
          end

          # The number of page +i+ (from 0) of its section, as the inspector,
          # a control surface, and a keyboard's title all say it.
          def self.number(i) = i + 1

          # A page by what it is, whatever its number: [section, drum or
          # shared part or nil, which of its pages].  +page+: a Page, or a
          # control surface's (Surface::SessionSide::Columns).
          def self.key(sec, page) = [sec, page.whose, page.nth].freeze

          # Where the page +key+ is in +pages+ ({ section => pages }):
          # [section, index], or nil when it's gone.
          def self.find(pages, key)
            sec, whose, nth = key
            i = pages[sec]&.index { |p| p.nth == nth && p.whose == whose } and [sec, i]
          end

          # The page to show in place of +key+, which is gone or empty: the
          # first of its drum that has something, else of its section; or nil.
          def self.near(pages, key)
            sec, whose, = key
            list = pages[sec] or return nil
            i = list.index { |p| !p.empty? && p.whose == whose } || list.index { |p| !p.empty? }
            i && [sec, i]
          end

          # A track's pages by section: { section => [Page, ...] }, frozen.
          # +index+ the places of each knob (#places); +second+ the row (an
          # index of the info's nodes) whose settings ENV's columns 1-4 are,
          # or nil; +filter_env+ true where FILTER's columns 5-8 are a filter
          # envelope's.
          Table = Data.define(:pages, :index, :second, :filter_env) do
            # Section +sec+'s pages ([] for none).
            def section(sec) = pages.fetch(sec, NO_PAGES)

            # Every place of knob +name+: [[section, page index, column],
            # ...], the shared envelope columns both.
            def places(name) = index.fetch(name, NO_PAGES)

            # The page index of SOURCE with drum voice +v+, or nil.
            def voice_page(v) = section(:source).index { |p| p.voice == v }
          end

          EMPTY = Table.new(pages: {}.freeze, index: {}.freeze, second: nil, filter_env: false)

          # The envelope stages, by column.
          STAGES = %i[attack decay sustain release].freeze

          # What the other envelope on ENV is, first come first (row roles of
          # Classify).
          SECOND = ['pitch env', 'mod env'].freeze

          # In a page's first columns (Builder#fill): one that the rest of its
          # section fills.
          FREE = Object.new.freeze

          # The setting names of a filter's second column.
          RESONANCE = %w[resonance reso quality q].freeze

          # Setting names that are a phase (an oscillator's start phase, a
          # unison's, a stereo LFO's offset): last in their section
          # (surface-friction-2, a house bass's SOURCE page was its two
          # phases).
          PHASE = /(\A|_)phase\z/

          # Each drum voice's key in every kit, so the snare is the second
          # key whichever kit or pattern plays: the upper row, then the
          # lower.  Other voices take the keys left, in their kit's order.
          SEATS = {
            kick: 1, snare: 2, clap: 3, rimshot: 4, closed_hat: 5, open_hat: 6, cymbal: 7, crash: 7, cowbell: 8, ride: 8,
            low_tom: 9, mid_tom: 10, high_tom: 11, low_conga: 12, mid_conga: 13, high_conga: 14, claves: 15, maracas: 16,
          }.freeze

          # The places given to a track's settings so far, per Session:
          # { track => { sounds: { instrument => { section or meaning => [knob
          # names by place] } }, playing: [graph, instrument] } }.
          MEMORY = Session::PerSession.new(:slot_memory)
          LOCK = Mutex.new

          module_function

          # The Table for +info+ (an InspectInfo with entries) of a track in
          # +session+.  +design_voices+: a kit's voices, in its definition's
          # order (all of them, playing or not; nil for a synth).
          # +voice_settings+: the knob each setting of each voice reads
          # ({ voice => { setting => knob name or nil } }).  +part_voices+:
          # the voices that play each part they share.  +params+: the
          # instrument's params in the order it declares them.
          # +instrument+: what the places are remembered for, +graph+: what
          # says which graph plays (its first root's id).  +own+ false while
          # another sound waits for its launch point: the graph playing has
          # the places it was given, in a view opened now too, nothing is
          # remembered, and the instrument's knobs that no row shows are left
          # out (the ones there are the next patch's).  +cutoff+: the name of
          # the instrument's declared `cutoff` (Classify.own_filters).
          def build(info, session, design_voices: nil, voice_settings: {}, part_voices: {}, params: [], instrument: nil, graph: nil, own: true, cutoff: nil)
            pages, second, filter_env, named = LOCK.synchronize do
              all = (MEMORY[session] ||= {})[info.track] ||= { sounds: {}, playing: nil }
              if own
                all[:playing] = [graph, instrument].freeze
                memory = all[:sounds][instrument] ||= {}
              else
                instrument = all[:playing]&.first == graph ? all[:playing].last : like(all[:sounds], info)
                memory = (all[:sounds][instrument] || {}).to_h { |k, v| [k, k == :patch ? v : v.dup] }
              end
              b = Builder.new(info, session, design_voices, voice_settings, part_voices, params, instrument, own, cutoff)
              [b.pages(memory), b.second, b.filter_env?, b.named]
            end
            index = {}
            pages.each { |sec, list| list.each_with_index { |p, i| [*p.slots, *p.encoders].each_with_index { |s, c| (index[s.name] ||= []) << [sec, i, c % COLUMNS + 1] if s } } }
            # (an entry's own word for a knob that its first touch names otherwise)
            named.each { |was, name| index[was] ||= index[name] if index[name] }
            Internal.plain_copy(Table.new(pages: pages, index: index, second: second, filter_env: filter_env))
          end

          # Which of +sounds+ (MEMORY's of a track) the graph of +info+ is, one
          # that came and went before any view had it for its own: the one
          # that remembers most of its settings, more than half, or nil (a
          # first touch lands a graph and its turn waits for the bar at once:
          # the page was laid out anew under the hand till then).
          def like(sounds, info)
            names = info.nodes.flat_map { |n| n.entries.filter_map { |e| e.name unless e.state == :fixed } }.uniq
            found, n = sounds.map { |k, m| [k, (names & m.except(:patch).each_value.grep(Array).flatten).length] }.max_by(&:last)
            found if n && n * 2 > names.length
          end

          # A page's +title+ with its section's before it ("AMP ENV"; FILTER's
          # own say it already).
          def full_title(sec, title)
            s = SECTION_TITLES[sec]
            title.start_with?(s) ? title : "#{s} #{title}"
          end

          def numbered(title, i) = i.zero? ? title : "#{title} #{Slots.number(i)}"

          # The title of page +key+ ("SOURCE CYMBAL 2"), there or not.
          def key_title(key)
            sec, whose, nth = key
            return curve_title(whose) if whose.to_s.include?('/')
            full_title(sec, numbered((whose || SECTION_TITLES[sec]).to_s.upcase.tr('_', ' '), nth))
          end

          # The title of the pages of the curve at +path+: WAVE, or by what reads
          # it, LFO CURVE.
          def curve_title(path)
            word, leaf = Session::Name.segments(path).last(2)
            (leaf == 'wave' ? leaf : "#{word} #{leaf}").upcase.tr('_', ' ')
          end

          # Works a track's Table out (see Slots).
          class Builder
            # The row of the envelope on ENV's columns 1-4 (#env_page).
            attr_reader :second

            # { the name an entry has => the knob its first touch makes }, where
            # they differ (FirstTouch).
            attr_reader :named

            # True if FILTER's page has a filter envelope (after #pages).
            def filter_env? = @voices.nil? && !filter_env.nil?

            def initialize(info, session, design_voices, voice_settings, part_voices, params, instrument, own, cutoff)
              @info = info
              @cutoff = cutoff
              @session = session
              @voices = design_voices
              @instrument = instrument
              # (whose drum a knob is, by what reads it, whatever its name: a
              # number of the kit's call that a first touch made a knob; one
              # that several drums read by its name)
              @settings = voice_settings
              @part_voices = part_voices
              @drum = voice_settings.flat_map { |v, list| list.filter_map { |s, k| k && [k, [v, s.to_s]] } }.group_by(&:first).select { |_, l| l.length == 1 }.transform_values { |l| l[0][1] }
              # (a live cable's amount is the cable's, on the MOD page)
              amounts = session.knobs.each_value.flat_map { |k| k.cables.filter_map { |c| c.amount.name if c.amount.is_a?(GraphNode::Knob) } }.to_h { |n| [n, true] }
              # (each setting by its knob's name, one that would make a knob
              # another setting would make too, a second effect's cutoff, by
              # its id)
              @entry = {}
              @key = {}.compare_by_identity
              @named = {}
              @touch = FirstTouch.new(session, info.track)
              @read = (info.knobs + info.nodes.flat_map(&:knobs)).to_h { |k| [k, true] }
              info.nodes.each do |n|
                n.entries.each do |own|
                  e = @touch.entry(n, own)
                  next if e.state == :fixed || e.name.nil? || amounts[e.name]

                  @named[own.name] = e.name unless e.name == own.name
                  @key[own] = k = @entry.key?(e.name) ? e.id : e.name
                  @entry[k] = e
                end
              end
              @own_places = own
              @own = !own ? {} : session.knobs.select { |k, _| (nm = Session::Name[k]).owner == info.track && !nm.plain? && !amounts[k] }
              @placed = {}
              # (the order of settings on a page, never when a knob was made:
              # a saved set makes the ones he turned first)
              @at = {}
              # (a drum's by its own graph, the same whichever others play)
              @rank = {}
              info.nodes.each { |n| all_keys(n).each { |k| @at[k] ||= @at.length; @rank[k] ||= n.rank } }
              params.each { |p| @at[Session::Name.join(info.track, p).to_sym] ||= @at.length }
              gather_curves
              # (the graph is walked from its output: back to the order it was built)
              info.knobs.reverse_each { |k| @at[k] ||= @at.length }
            end

            # { section => [Page, ...] }, updating +memory+.
            def pages(memory)
              @memory = memory
              keep_homes
              out = {}
              env = @voices ? nil : env_page
              filter = @voices ? nil : filter_columns
              out[:source] = @voices ? voice_pages : fill(:source, 'SOURCE', rest(:source) { |list| loose(list) })
              out[:filter] = fill(:filter, 'FILTER', filter&.include?(FREE) ? panel_ahead(rest(:filter)) : fitted(rest(:filter), COLUMNS - (filter&.length || 0)), first: filter)
              amp = rest(:amp)
              # (a kit's own settings, its tune: SOURCE's keys are its voices')
              amp = rest(:source) { |list| loose(list) } + amp if @voices
              out[:amp] = @voices ? fill(:amp, 'AMP', amp) : [env || Page.new(title: 'ENV', seat: nil, voice: nil, nth: 0, slots: [nil] * COLUMNS), *fill(:amp, 'AMP', amp).map { |p| p.with(nth: p.nth + 1) }]
              out[:mod] = fill(:mod, 'MOD', rest(:mod))
              out[:fx] = fill(:fx, 'FX', rest(:fx))
              out[:track_fx] = fill(:track_fx, 'TRACK FX', insert)
              @curves.each { |path, c| add_curve(out[c.section] ||= [], path, c) }
              out.reject { |_, list| list.all?(&:empty?) }
            end

            private

            # A drawn curve's points: the keys of their settings by kind, one a
            # point (nil: it has none).
            Drawn = Struct.new(:section, :height, :joint, :x)

            # The settings that are points of a drawn curve, off the other pages:
            # @curves { path => Drawn }.
            def gather_curves
              @curves = {}
              @pointed = {}
              # (one that bends a cable is on no row: its knobs alone)
              names = @entry.filter_map { |k, e| [k, e.name] if e.name } + @own.keys.filter_map { |k| [k, k] unless @entry.key?(k) }
              names.each do |k, name|
                path, i, kind = MB::Sound::Curve::Handles.point_of(name)
                next if path.nil?
                @pointed[k] = true
                c = @curves[path] ||= Drawn.new(section_of(k, path), [], [], [])
                c[kind][i] = k
              end
            end

            # The section of the curve at +path+ with setting +k+: its row's, or of
            # the setting that it moves (:"keys/lp4/cutoff/keytrack/curve").
            def section_of(k, path)
              row = @entry[k]&.row
              row ||= @entry.values.select { |e| e.name && e.row && Session::Name.under?(path, e.name) }.max_by { |e| e.name.length }&.row
              sec = row && @info.nodes[row].section
              sec && sec != :plumbing ? sec : :mod
            end

            # Adds the pages of curve +c+ at +path+ to +list+, its section's: after
            # the front ones, or first where those have no main setting (an
            # oscillator that is a curve has its start phase there).
            def add_curve(list, path, c)
              n = [c.height.length, c.joint.length, c.x.length].max
              title = Slots.curve_title(path)
              rows = [[title, c.height, ->(i) { (i + 1).to_s }]]
              rows << ["#{title} X", c.x, ->(i) { "#{i + 1} x" }] if c.x.any?
              pages = rows.flat_map { |t, keys, label|
                (0...n).each_slice(COLUMNS).with_index.map { |s, p|
                  pad = [nil] * (COLUMNS - s.length)
                  Page.new(title: Slots.numbered(t, p), seat: nil, voice: nil, nth: 0, curve: path,
                           slots: s.map { |i| keys[i] && slot(keys[i], label.(i)) } + pad,
                           encoders: s.map { |i| c.joint[i] && slot(c.joint[i], "#{i + 1}-#{(i + 1) % n + 1}") } + pad)
                }
              }.each_with_index.map { |p, i| p.with(nth: i) }
              front = list.take_while { |p| !p.detail }
              main = front.any? { |p| p.curve || p.slots.any? { |s| s && (e = @entry[s.name] || @entry[s.id]).nil? || e && e.relevance <= 2 } }
              list.insert(main ? front.length : 0, *pages)
            end

            def slot(key, label = nil)
              e = @entry[key]
              @placed[key] = true
              Slot.new(name: e&.name || key, id: e&.id, label: (label || e&.label || leaf(key)).to_s)
            end

            def leaf(name) = (Session::Name[name].leaf rescue name).to_s

            # The keys of row +n+'s settings that turn.
            def keys(n) = all_keys(n).reject { |k| @pointed[k] }
            def all_keys(n) = n.entries.filter_map { |e| @key[e] }

            # The patch's rows of a section, or of a role: an envelope or a
            # filter of the track's effect insert is on TRACK FX alone
            # (page-hold-1).
            def rows = @rows ||= @info.nodes.select { |n| n.section && n.section != :plumbing && n.section != :track_fx }

            # The knob of row +n+'s setting +param+ that a control on it
            # turns: the row's own entry of that name, else the knob
            # driving it (through a cable too: its base, never the cable's
            # amount), else nil.
            def knob_for(n, param)
              own = n.entries.find { |e| @key[e] && (leaf(e.name) == param.to_s || e.label.to_s.split.last == param.to_s) }
              return @key[own] if own

              [n.knob_of(param), *n.param_feeds[param]].find { |k| k && @entry.key?(k) && !((v = @own[k] || @session.knob_named(k)) && Settings.yields?(v)) }
            end

            # What the column of a meaning says: +word+, or the name of the
            # knob +k+ there where it is the panel's and only takes part in row
            # +n+'s setting +param+ (brass_section's `blare` in its cutoff).
            def meaning(n, param, k, word)
              fed = n.knob_of(param) != k && n.param_feeds[param]&.include?(k)
              # (one named after another stage, a decay in the release too: the
              # stage's, so no two columns say the same)
              fed && (v = @own[k] || @session.knob_named(k)) && !Settings.inner?(v) && STAGES.none? { |s| s.name == leaf(k) } ? leaf(k) : word
            end

            # How many of row +n+'s settings are on the instrument's own
            # panel (of two envelopes with one role, the one it was written
            # to be turned).
            def declared(n, params) = params.count { |p| (v = @own[knob_for(n, p)]) && Session::Knobs.panel_knob?(v) }

            # The row of role +what+ for a meaning: the one that had it, if
            # it is still there, else the one with the most panel knobs,
            # the first of them.
            def pick_row(list, params, was)
              list = list.select { |n| params.any? { |p| knob_for(n, p) } }
              list.find { |n| was && params.map { |p| knob_for(n, p) } == was } || list.each_with_index.min_by { |n, i| [-declared(n, params), i] }&.first
            end

            def env_page
              amp = pick_row(rows.select { |n| n.what == 'amp env' }, STAGES, @memory[:amp_env])
              second = nil
              # (not in the place a filter envelope left: the pitch sweep of a
              # boom is SOURCE's, where it was)
              SECOND.each { |w| second ||= pick_row(rows.select { |n| n.what == w }, STAGES, @memory[:second_env]) } unless filter_env
              @second = second && @info.nodes.index { |n| n.equal?(second) }
              return nil if amp.nil? && second.nil?

              a = stages(amp)
              b = stages(second)
              @memory[:amp_env] = a
              @memory[:second_env] = b
              word = second && second.what.delete_suffix(' env')
              columns = b.each_with_index.map { |k, i| k && slot(k, meaning(second, STAGES[i], k, "#{word} #{STAGES[i]}")) } +
                        a.each_with_index.map { |k, i| k && slot(k, meaning(amp, STAGES[i], k, STAGES[i].name)) }
              Page.new(title: 'ENV', seat: nil, voice: nil, nth: 0, slots: columns)
            end

            # The filter envelope's row, or nil.
            def filter_env = @filter_env ||= pick_row(rows.select { |n| n.what == 'filter env' }, STAGES, @memory[:filter_env])

            # +list+ with the panel's knobs first, for a page with two columns
            # to fill: the envelope's amount before a drive or a second filter.
            def panel_ahead(list)
              list.partition { |k| (v = @session.knob_named(@entry[k]&.name || k)) && Session::Knobs.panel_knob?(v) }.flatten(1)
            end

            # +list+, with the panel's knobs first if one of them would miss the
            # front page's +room+ columns for a number inside the sound
            # (felt_piano's `action`, behind the cutoffs of its other filters).
            def fitted(list, room)
              ahead = panel_ahead(list)
              list.first(room).to_set == ahead.first(room).to_set ? list : ahead
            end

            # The knobs of envelope +n+'s stages (nil for none).
            def stages(n) = STAGES.map { |p| n && knob_for(n, p) }

            # FILTER's first page: the main filter's cutoff and resonance
            # (nils without a filter that has a cutoff), then, with a filter
            # envelope, two FREE columns and its stages.  One that the same
            # filter had before leaves its columns empty.
            def filter_columns
              was = @memory[:cutoff]
              main = main_filter || [nil, nil]
              if (env = filter_env)
                @memory[:filter_env] = k = stages(env)
                [*main, FREE, FREE, *k.each_with_index.map { |x, i| x && slot(x, meaning(env, STAGES[i], x, STAGES[i].name)) }]
              elsif @memory[:filter_env] && was && was == @memory[:cutoff]
                [*main, FREE, FREE, nil, nil, nil, nil]
              else
                @memory.delete(:filter_env)
                main
              end
            end

            # The cutoff and resonance of the main filter, or nil without one
            # that has a cutoff.
            def main_filter
              list = rows.select { |n| n.section == :filter && !n.what.to_s.end_with?(' env') }
              # (the one the instrument's declared `cutoff` turns, before one
              # another knob of its panel does: roller's `tone`)
              own = list.select { |r| @cutoff && knob_for(r, :cutoff) == @cutoff }
              n = pick_row(own.empty? ? list : own, %i[cutoff], @memory[:cutoff]) or return nil
              cut = knob_for(n, :cutoff)
              @memory[:cutoff] = [cut]
              res = RESONANCE.filter_map { |r| knob_for(n, r.to_sym) }.first
              [slot(cut, meaning(n, :cutoff, cut, 'cutoff')), res && slot(res)]
            end

            # Section +sec+'s entries not on a column yet, in the
            # inspector's order; the block may add to them before the
            # phases go last.
            def rest(sec)
              list = @info.nodes.select { |n| n.section == sec && (@voices.nil? || n.voice.nil?) }.flat_map { |n| keys(n) }
              list = list.reject { |k| @placed[k] }.each_with_index.sort_by { |k, i| [@entry[k].relevance, i] }.map(&:first)
              list = yield(list) if block_given?
              detail, front = list.partition { |k| detail?(k) }
              phases, others = front.partition { |k| (@entry[k]&.label || leaf(k)).to_s.split.last.to_s.match?(PHASE) }
              # (what a touch would rebuild the sound for, after what turns)
              panel_first(own_first(others)) + phases + detail.partition { |k| @entry[k]&.state != :rebuild }.flatten(1)
            end

            # +list+ with the panel's knobs that only take part in another's
            # setting (fretless_bass's `hammer`, which shortens the glide time)
            # after the panel's others: the setting is the one's named after it.
            def own_first(list)
              part = {}
              @info.nodes.each { |n|
                n.param_feeds.each { |_, names|
                  mine = names.select { |k| (v = @session.knob_named(k)) && Session::Knobs.panel_knob?(v) }
                  main = mine.find { |k| n.label.to_s == leaf(k) }
                  (mine - [main]).each { |k| part[k] = true } if main
                }
              }
              late, ahead = list.partition { |k| part[@entry[k]&.name || k] }
              late.empty? ? list : ahead + late
            end

            # +list+ with the inner numbers that give way to a panel's knobs
            # (Settings.yields?) after the last of those.
            def panel_first(list)
              knobs = list.to_h { |k| [k, @session.knob_named(@entry[k]&.name || k)] }
              last = list.rindex { |k| knobs[k] && !Settings.inner?(knobs[k]) } or return list

              late, ahead = list[0..last].partition { |k| knobs[k] && Settings.yields?(knobs[k]) }
              ahead + late + list[last + 1..]
            end

            # True for a setting that goes behind the front pages.
            def detail?(k)
              e = @entry[k]
              # (a drum's, by its voice's name: a cymbal's oscillators, which
              # the hats read too, are on a row of no voice; what a kit's voices
              # share.  An effect after the kit is as any other)
              return true if @voices && (v = @own[k]) && Settings.inner?(v) && (e.nil? || voice_of(Session::Name[k]) || e.row && @info.nodes[e.row].part)

              e ? e.relevance == Entries::DETAIL : (v = @own[k]) && Settings.inner?(v)
            end

            # Where setting +k+ sorts beside others: as the graph has them, row
            # by row in declared order; one on no row as the instrument declares
            # its params, then in the order the graph was built, then (a drum
            # that doesn't play) node by node; the path the last tie-break.
            def order(k)
              return [@at[k], '', 0, ''] if @at[k]

              d = Settings.declaration(@session.knob_named(k))
              i = d.owner.declared.keys.index(d.member) if d.respond_to?(:owner) && d.owner.respond_to?(:declared)
              [@at.length, Session::Name.cut(k).first, i || 99, k.to_s]
            end

            # The same for a front setting of drum +v+: the drum's own knobs,
            # then its numbers, each in its settings' order.
            def drum_order(v, k)
              s = setting_of(k) || (@entry[k] ? leaf(@entry[k].name || k).delete_prefix("#{v}_") : leaf(k))
              list = @settings[v]&.keys || []
              [@own.key?(k) && !bound?(k) ? 0 : 1, list.index(s.to_sym) || list.length, *order(k)]
            end

            # +list+ and the instrument's own knobs that no row shows.
            def loose(list)
              list + @own.select { |k, v|
                nm = Session::Name[k]
                !@entry.key?(k) && !orphan?(nm) && !@touch.doubles.key?(k) && Session::Knobs.panel_knob?(v) && !Surface::SessionSide::STRIP_LEAVES.include?(nm.leaf) &&
                  !@info.insert_knobs.key?(k) && (@voices.nil? || voice_of(nm).nil?)
              }.keys.sort_by { |k| order(k) }
            end

            # True for an effect's knob (:"pad/fx/wet") that nothing in the graph
            # reads: read as the effect builds, or its effect is gone.
            def orphan?(name) = name.parts[1].to_s == 'fx' && !@read[name.to_sym]

            # TRACK FX, in chain order: each effect's rows by relevance,
            # then its knobs that no row shows.
            def insert
              list = @info.nodes.select { |n| n.section == :track_fx }.flat_map { |n| keys(n).map { |k| [n.link || 0, @entry[k].relevance, k] } }
              list += @info.insert_knobs.filter_map { |k, link| [link, 1, k] unless @entry.key?(k) }
              list = list.each_with_index.sort_by { |(link, rel, _), i| [link, rel, i] }.map { |(_, _, k), _| k }.uniq
              list.partition { |k| !detail?(k) }.flatten(1) # (no effect's detail before the next one's settings)
            end

            # The drum voice a kit knob is of, or nil: the one whose setting it
            # is, else the one it is named after (:"drums/kick/tone[1]/phase").
            def voice_of(name)
              return @drum[name.to_sym]&.first if @drum.key?(name.to_sym)

              parts = name.parts
              v = parts.length > 2 ? parts[1].to_sym : nil
              v && @voices.include?(v) ? v : nil
            end

            # A page a voice, each on its seat, playing or not; after them,
            # in the same order, the pages behind each (more than eight
            # settings, its inner numbers), so no drum's front page depends
            # on how many another has; then those of the parts they share.
            def voice_pages
              own = @own.keys.group_by { |k| voice_of(Session::Name[k]) }
              lists = Slots.seats(@voices).map do |v, seat|
                rows = @info.nodes.select { |n| n.voice == v }.flat_map { |n| keys(n) }
                declared = own[v] || []
                first = Entries::KIT_FIRST.map { |s| voice_setting(v, s, declared, rows) }
                front, behind = ((declared + rows).uniq - first.compact).partition { |k| !detail?(k) }
                list = front.sort_by { |k| drum_order(v, k) } + behind.sort_by { |k| [@rank[k] || Float::INFINITY, *order(k)] }
                fill([:source, v], v.to_s.upcase.tr('_', ' '), list, first: first.map { |k| k && slot(k, setting_of(k)) }, seat: seat, voice: v)
              end
              shared = @info.nodes.select(&:part).group_by(&:part).sort.flat_map { |w, rows|
                fill([:source, w], w.to_s.upcase.tr('_', ' '), rows.flat_map { |n| keys(n) }, part: w)
              }
              lists.filter_map(&:first) + lists.flat_map { |l| l.drop(1) } + shared
            end

            # The key of drum voice +v+'s setting +s+ (its tune): its knob, or
            # the one a number in the kit's call makes when first turned
            # (:"drums/kick_tune"), or nil.  A library kit that gives its
            # drums knobs says with them which settings each drum has.
            def voice_setting(v, s, declared, rows)
              k = Session::Name.join(@info.track, v, s)
              return k if declared.include?(k) || rows.include?(k)
              # (+rows+' too: while a swap waits the knobs of the sound playing
              # are no longer the track's)
              mine = declared + rows.select { |x| @entry[x]&.state == :live && voice_of(Session::Name[@entry[x].name]) == v }
              return nil if @instrument && mine.any? { |x| !detail?(x) && !bound?(x) }

              declared.find { |x| @drum[x] == [v, s] } ||
                rows.find { |r| (e = @entry[r]) && !detail?(r) && (e.label.to_s == s || leaf(e.name) == "#{v}_#{s}") }
            end

            # The setting of its drum knob +k+ is ("tune"), or nil.
            def setting_of(k) = @drum[k]&.last

            # True for a knob that a first touch made of a number in the code.
            def bound?(k)
              @bound ||= begin
                patch = @session.arrangement.tracks[@info.track]&.patch
                patch.respond_to?(:literal_bindings) ? patch.literal_bindings.to_h { |_, kn| [kn, true] } : {}
              end
              @bound.key?(k)
            end

            # Pages of the settings +names+ (keys) after columns +first+ (page 1's, nil an empty
            # one, FREE one of theirs), titled +title+: each name where +where+ remembers it,
            # new ones after the rest.  +seat+ and +voice+ a drum voice's,
            # +part+ a shared part's.
            def fill(where, title, names, first: nil, seat: nil, voice: nil, part: nil)
              names = names.reject { |k| @placed[k] || (@home[k] && @home[k] != where) }
              names |= @home.filter_map { |k, w| k if w == where && !@placed[k] }
              kept = @memory[where]
              # (none of what it remembers is here: another patch, started anew)
              kept = nil if kept && (kept & names).empty?
              here = names.to_h { |k| [k, true] }
              kept = rename(kept || [], names, here)
              kept = @memory[where] = keep(kept, names - kept, here, first ? first.count { |x| !FREE.equal?(x) } : 0, detail: names.select { |k| detail?(k) }, first: !first.nil? && first.any? { |x| x && !FREE.equal?(x) })
              behind = names.select { |k| detail?(k) }.to_h { |k| [@entry[k]&.name || k, true] }
              cells = kept.map { |k| slot(k, setting_of(k)) if here[k] }
              cells.pop while !cells.empty? && cells.last.nil?
              cells = first.map { |x| FREE.equal?(x) ? cells.shift : x } + cells if first
              return [] if cells.none?

              cells.each_slice(COLUMNS).with_index.map { |s, i|
                Page.new(title: Slots.numbered(title, i), seat: seat, voice: voice, slots: distinct(s) + [nil] * (COLUMNS - s.length),
                         part: part, drums: @part_voices.fetch(part, NO_PAGES), nth: i, detail: (i.positive? || part) && s.none? { |x| x && !behind[x.name] })
              }
            end

            # A page's +slots+ with no label twice: a later one says whose it
            # is, by its row's label (a second filter's cutoff, "lp4 cutoff").
            def distinct(slots)
              seen = {}
              slots.map { |s|
                next s unless s
                next seen[s.label] = s unless seen.key?(s.label)

                e = @entry[s.name] || @entry[s.id]
                label = base = "#{e&.row ? @info.nodes[e.row].label : Session::Name[s.name].parts[-2]} #{s.label}".strip
                n = 1
                label = "#{base} #{n += 1}" while seen.key?(label)
                seen[label] = s.with(label: label)
              }
            end

            # Places +kept+ with the +new+ names after them, those of +detail+
            # from the page after the front's last on (from the first page if
            # there is nothing else).  Where one would land on a page while a
            # setting that is gone still has its column on an earlier one, it
            # takes that one: a patch edited over and over keeps to the pages
            # its settings need.  +off+: the columns before these; +first+:
            # one of them is filled.
            def keep(kept, new, here, off, detail: [], first: false)
              kept = kept.dup
              front = new - detail
              front.each { |n| place(kept, n, here, off, 0) }
              return kept if front.length == new.length

              behind = detail.to_h { |k| [k, true] }
              last = kept.rindex { |k| here[k] && !behind[k] }
              page = last ? (off + last) / COLUMNS + 1 : first ? 1 : 0
              from = [page * COLUMNS - off, 0].max
              (new & detail).each { |n| place(kept, n, here, off, from) }
              kept
            end

            # The settings that stay in the section they are in, wherever their
            # row is now ({ key => where }): an LFO's depth whose first touch
            # puts it on the wave it moves, and an inner number whose row stands
            # for another node once two alike differ (a drone's oscillators, one
            # touched), as long as the graph reads it.
            #
            # Only while the patch is the same but for its binds: in another
            # one a name can be a snare's that was a kick's.
            def keep_homes
              patch = @session.arrangement.tracks[@info.track]&.patch
              patch = patch.unbound_patch if patch.respond_to?(:unbound_patch)
              same = patch && @memory[:patch].equal?(patch)
              @memory[:patch] = patch if @own_places
              return @home = {} unless same

              placed = @memory.select { |w, l| l.is_a?(Array) && FILLED.include?(w.is_a?(Array) ? w[0] : w) }
              @home = placed.each_with_object({}) do |(w, l), all|
                l.each { |k| all[k] ||= w if k && (@entry.key?(k) || @read[k] && @own.key?(k)) }
              end
            end

            # The sections that #fill lays out.
            FILLED = %i[source filter amp mod fx track_fx].freeze

            # +kept+ with a setting that comes back under another name in its
            # old place: a number that is a knob in one build and one to bind
            # in the next (an oscillator's phase, once it is synced).
            def rename(kept, names, here)
              was = (@memory[:marks] ||= {})
              kept = rename_effects(kept, names, here)
              new = (names - kept).select { |k| mark(k) }.to_h { |k| [mark(k), k] }
              kept = kept.map { |k| here[k] || !(m = was[k]) ? k : new.delete(m) || k } unless new.empty?
              names.each { |k| (m = mark(k)) && was[k] = m }
              kept
            end

            # The same for the numbers of effects, whose knobs are named as they
            # are touched: of two cutoffs the one touched first is
            # :"pad/fx/cutoff", wherever it stands.  A number goes by what it is
            # (#mark), a knob by its name, wherever its effect moved.
            def rename_effects(kept, names, here)
              was = (@memory[:effects] ||= {})
              effect = names.to_h { |k| [k, mark(k)] }.select { |_, m| m && m[0] == :effect }
              now = effect.invert
              stay = kept.select { |k| here[k] && was[k]&.last }.to_h { |k| [k, true] }
              out = kept.map { |k|
                next k if stay[k] || !(m = was[k]&.first)

                n = now[m]
                n && !stay[n] ? n : effect[k] && effect[k] != m ? nil : k
              }
              effect.each { |k, m| was[k] = [m, @entry[k].line.nil?].freeze }
              out
            end

            # What setting +k+ is, whatever its name: its row's label and its
            # own ("osc2", "phase"); of a row that shares its label the call it is in, or nil.
            def mark(k)
              e = @entry[k] or return nil
              n = @info.nodes[e.row] if e.row
              # (two delays' wets, by the call each is in)
              return (s = @touch.effect_setting(e)) && [:effect, *s].freeze if n&.section == :track_fx

              whose = ->(n) { [n.voice, n.label, n.section == :track_fx] }
              @alone ||= @info.nodes.select { |n| n.section && n.section != :plumbing }.map(&whose).tally
              return [*whose.(n), e.label.to_s.split.last].freeze if n && @alone[whose.(n)] == 1

              # (two crushers' dithers, by the call each is in)
              (s = @touch.setting(e)) && [:call, *s].freeze
            end

            # Puts +n+ in +kept+, at index +from+ or later.
            def place(kept, n, here, off, from)
              page = (off + [kept.length, from].max) / COLUMNS
              hole = (from...kept.length).find { |i| !here[kept[i]] }
              return kept[hole] = n if hole && (off + hole) / COLUMNS < page

              kept << nil while kept.length < from
              kept << n
            end
          end

          # { voice => seat } of a kit's +voices+, by seat: SEATS', then the
          # ones left in the kit's order.
          def seats(voices)
            out = {}
            taken = {}
            voices.each { |v| (k = SEATS[v]) && !taken[k] && (out[v] = k) && taken[k] = true }
            free = (1..[16, voices.length].max).reject { |k| taken[k] }
            voices.each { |v| out[v] ||= free.shift || taken.length + out.length + 1 }
            out.sort_by(&:last).to_h
          end
        end
      end
    end
  end
end

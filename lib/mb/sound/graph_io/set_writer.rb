require_relative 'set_writer/expanded'

module MB
  module Sound
    module GraphIO
      # Writes a set document (`graph 2, kind: :set`): the Set layer of a
      # Session (an Arrangement) as the console commands that make it, so a
      # set can be reopened (graph-io phase 3):
      #
      #     graph 2, name: "night_bus", kind: :set, saved: ..., mb_sound: ...
      #     knob :cut, 700.0, range: 100.0..8000.0, curve: :exp, unit: "Hz"
      #
      #     bpm 124
      #     master { |mix| mix.softclip(0.5, 0.97) }
      #     bus(:hall) { |sig| sig.reverb(:hall, mix: 1) }
      #     track(:bass, send: { hall: -12.db }) { |clip| ... }
      #     bass_a = acid(A1, R, ...).loop.named(:bass_a)
      #     scene :drop, bass: bass_a, cut: 2600
      #     mutes :rhythm, :drums, :bass
      #     flow do
      #       intro 4
      #       ...
      #     end
      #
      # Tempo, meter, master gain, launch quantization, the session's knobs
      # (as `knob` header lines, with their held values), the master chain,
      # buses (their chains built once from their blocks, like the
      # master's), tracks with their routing (to: a bus, send: levels as
      # held gains or the knob names they follow; trigger tracks as
      # `sidechain(:pump) { |clip| ... }`) (patches print as blocks: the patch is built once from the
      # track's clip, or the first clip a scene gives it, keeping the random
      # state, and its recipe printed with the block's parameter name), the
      # clips and kits scenes play, scenes, mute groups, sections declared
      # outside a flow, the form playing (else the one built last), and the
      # metadata the set and its named pieces carry (`meta` lines at the
      # end; Meta), the session's captures (a `captures` line after the
      # clips), and knobs following a node as `turn` lines.  Not
      # saved: the journal, undo, markers, and
      # the MIDI log (takes keep those); what was playing only as the
      # `playing` line, which starts nothing until the next start.  Scene blocks print as their
      # source when they hold only Loader::SCENE_COMMANDS (`scene(:gap) {
      # meter 2, 4 }`); others go through MB::Sound.live_error (DumpError
      # in scripts; left out with a warning live).  goto Procs and graphs
      # the writer can't print raise DumpError.
      #
      # Patches rebuilt from a document use the seeds the save printed, so
      # a loaded set plays the same every time, while the set it came from
      # draws new seeds for each build.
      class SetWriter < Writer
        include Expanded

        # Warnings (parts left out).
        attr_reader :warnings

        # The tracks the text is without: { name => why }.
        attr_reader :left_out

        # The word an asked-for leaving out (+without:+) gives as its reason.
        ASKED = 'the save asked for it'

        # +without+ names tracks to leave out.  With +leave_out: true+ a track
        # that can't be written as code is left out too, instead of keeping
        # the whole set from being written (his K102); #left_out has them, and
        # the text says so at its top.
        def initialize(arrangement, name: nil, meta: {}, assets: nil, from: nil, without: nil, leave_out: false)
          @left_out = Array(without).to_h { |n| [n.to_sym, ASKED] }
          unknown = @left_out.keys - arrangement.tracks.keys
          raise ArgumentError, "without: names tracks of the set (no track #{unknown.map(&:inspect).join(', ')})" unless unknown.empty?
          @leave_out = leave_out
          @arrangement = arrangement
          @session = arrangement.session
          @graph = arrangement
          @doc = nil
          @name = name
          @kind = :set
          @inputs = {}
          @params = {}
          @options = {}
          @from = from
          @index, @described = GraphIO.header_split(nil, meta)
          @assets = assets
          @warnings = []
        end

        def to_s
          building do
            files = @assets&.entries&.length
            MB::Sound.keeping_random_state { text }
          rescue TrackProblems => e
            # (again without them: their knobs, clips, scene values, cables,
            # and files; each time with fewer tracks)
            @left_out = @left_out.merge(e.tracks)
            (@lost_code ||= {}).merge!(e.code)
            @assets&.drop_after(files)
            retry
          end
        end

        # Raised by #text for tracks that can't be written, where they may be
        # left out: +tracks+ is { name => why }, +code+ { name => the lines it
        # could print }.
        class TrackProblems < StandardError
          attr_reader :tracks, :code

          def initialize(tracks, code)
            @tracks = tracks
            @code = code
            super(tracks.keys.join(', '))
          end
        end
        private_constant :TrackProblems

        # The lines this document prints for one +name+ of the set, as the
        # console's `ruby :name` shows them (replay-save-1, the maintainer,
        # 2026-11-23: "print graph"): a track's line (its clip's lines
        # before it, its wire line after), a bus's, a knob's, or a mute
        # group's, after the `knob` lines of the knobs they read.  Returns
        # nil for a name the set doesn't print; raises DumpError (with the
        # code it could print) like #to_s.
        #
        # With +expand: true+, a track's library instrument is written out as
        # the track's own block (Expanded).
        def piece(name, expand: false)
          @expand = expand
          building { piece_text(name.to_sym) }
        ensure
          @expand = false
        end

        # Track +name+'s effect insert as Ruby, the value its track line's
        # fx: prints (`[:juno1, ->(sig) { sig.lp4(900) }]`, after any
        # variable lines its blocks need), for `fx :name`
        # (Arrangement::Fx::Chain).  Raises DumpError for a block that
        # can't be printed, ArgumentError for no such track.
        def fx_text(name)
          building {
            start_text
            clips
            tr = @arrangement.tracks[name] or raise ArgumentError, "no track #{name.inspect}"
            value, vars = fx_value(tr)
            unless @problems.empty?
              raise DumpError.new("can't print #{name.inspect}'s effects yet: #{@problems.uniq.join('; ')}", problems: @problems.uniq, code: vars.join("\n"))
            end
            (vars + [lit(value)]).join("\n")
          }
        end

        private

        # Runs the block (a build of the document's text) in the set's
        # Session.  Patches and master blocks build there (knob(:x)), one
        # after another from one random state, so each draws its own seeds
        # (omnibus10: every block from the same state drew the same seeds,
        # so a loaded set's noises were one noise), and the save leaves the
        # random state as it was.  The builds print the seeds they draw
        # even inside MB::Sound.with_seed (bin/save_presets.rb saves sets in
        # one; Recipe::SeedRecording would take them as derived): they are
        # fresh builds for the document.
        def building
          st = GraphNode::Recipe.state
          seeded = st.seeded
          st.seeded = 0
          # (what COMPARE has aside is what was made: Knob.as_edited)
          GraphNode::Knob.as_edited do
            MB::Sound.keeping_random_state do
              Session.with_context(session: @session) { yield }
            end
          end
        ensure
          st.seeded = seeded if st
        end

        def piece_text(name)
          start_text
          clips # (names the clips the track line uses)
          body =
            if (tr = @arrangement.tracks[name])
              own = track_clip(tr)
              typed = -> { (own ? @clip_lines[own] : []) + tracks(only: name) }
              @expand ? typed.() + kept_lines(name) : wired(typed.() + row_lines(only: name) + wire_lines(only: name) + edit_turns(name), follow_lines(only: name), only: name)
            elsif name == Session::ChainSounds::MASTER || @session.bus_definitions.key?(name)
              lines = name == Session::ChainSounds::MASTER ? master : buses(only: name)
              wired(lines + edit_turns(name), follow_lines(only: name), only: name) unless lines.empty?
            elsif @knobs.key?(name)
              wired(knob_lines(@lit, @knobs[name]), follow_lines(only: name), only: name)
            elsif @session.mute_groups.key?(name)
              mute_groups(only: name)
            end
          return nil unless body

          @problems.concat(@track_problems.values.flatten)
          unless @problems.empty?
            raise DumpError.new("can't print #{name.inspect} yet: #{@problems.uniq.join('; ')}", problems: @problems.uniq, code: body.join("\n"))
          end
          code = body.join("\n")
          # (the knob lines of the knobs it reads, as the header has them)
          head = @knobs.reject { |n, _| n == name }.select { |_, k|
            ref = @knob_nodes[k]
            code.match?(/(?<![\w:])#{Regexp.escape(ref)}(?![\w])/)
          }.flat_map { |_, k| knob_lines(@lit, k) }
          (head + body).join("\n") + "\n"
        end

        # Sets up what #text and #piece_text share.
        def start_text
          @problems = []
          @track_text = {}
          @track_problems = {} # (each a track's own: { name => [text] })
          @warnings = []
          @lit = GraphNode::Recipe::RubyWriter.new(nil)
          # (a library track's inner cells print in its `with`, not as knob
          # lines: Library::Variants; live knobs M1b)
          @knobs = @session.knobs.reject { |n, k| variant_cell?(k) || left_out?(n) }
          # (knobs print as the names the set's `knob` lines define; a name
          # that isn't a Ruby identifier, like a bound literal's :"bass/resonance",
          # as knob(:"bass/resonance"))
          @knob_nodes = @knobs.each_with_object({}.compare_by_identity) { |(n, k), h| h[k] = @expand ? "knob(#{n.inspect})" : GraphIO.knob_reference(n) } # (code to paste has no `knob` header names)
          @used = Set.new(@knobs.keys.map(&:to_s))
          @strip_knobs = Set.new # (level and pan knobs saved on their track's line: #strip_options)
          @placed = Set.new.compare_by_identity # (cells whose definitions the code printed: #definitions)
          @followed = Set.new.compare_by_identity # (knobs whose follows print as turn lines: #follow_lines)
          @cables = nil # (the live cables to print: #cables)
          @wires = nil # (their printer: #wires)
        end

        def text
          start_text
          body = []
          clocks = clock_lines
          body.concat(settings)
          # Clips first: patches and graphs may use them by name
          body.concat(clips)
          above = body.length # (the variables of sources read twice: #wired)
          body.concat(capture_lines)
          body.concat(master)
          body.concat(buses)
          body.concat(tracks)
          body.concat(row_lines)
          body.concat(wire_lines)
          body.concat(stage_lines)
          after = follow_lines
          after.concat(control_lines)
          after.concat(scenes)
          after.concat(mute_groups)
          after.concat(sections)
          after.concat(form)
          after.concat(playing_lines)
          after.concat(meta_lines)
          body = wired(body, after, above: above, clocks: clocks)
          scheduled_wires
          lost = lost_knob_lines(body + clocks)
          snaps = snap_lines

          if @leave_out && @problems.empty? && !@track_problems.empty? && (kept_tracks.keys - @track_problems.keys).any?
            why = @track_problems.to_h { |n, list| [n, list.map { |t| t.delete_prefix("track #{n.inspect}: ") }.uniq.join('; ').gsub(/\s+/, ' ')] }
            raise TrackProblems.new(why, why.to_h { |n, _| [n, piece_lines(n)] })
          end
          @problems.concat(@track_problems.values.flatten)
          unless @problems.empty?
            raise DumpError.new("can't save this set yet: #{@problems.uniq.join('; ')}", problems: @problems.uniq, code: body.join("\n"))
          end

          header = left_out_lines
          header << '# mb-sound set document: a Ruby subset that MB::Sound.preset and'
          header << '# MB::Sound::GraphIO.load read without running it (no eval).'
          header << graph_line(@lit, {})
          code = (body + clocks).join("\n")
          @knobs.each_value { |k| header.concat(knob_lines(@lit, k)) unless (@strip_knobs.include?(k.name) || at_definition?(k) || amount_said?(k, code)) && !read_by_name?(k, code) }
          # (a library track's inner number that something reads by name; one of
          # a track left out: #lost_knob_lines)
          @session.knobs.each { |n, k| header.concat(knob_lines(@lit, k)) if !@knobs.key?(n) && !left_out?(n) && read_by_name?(k, code) }
          header.concat(lost)
          header.concat(clocks)
          (@assets&.entries || []).each do |e|
            header << "asset #{e.name.inspect}#{", sha256: #{e.sha256.inspect}" if e.sha256}"
          end
          header.concat(@warnings.uniq.map { |w| "# WARNING(graph-io): #{w}" })
          (header + [''] + body + snaps).join("\n") + "\n"
        end

        # The first lines of a set without some of its tracks.
        def left_out_lines
          @left_out.map { |n, why| "# LEFT OUT: track #{n.inspect} is not in this file: #{"it can't be written as code, " unless why == ASKED}#{why}" }
        end

        # The knob lines of tracks left out that the +text+ kept still reads
        # (another track's filter on `knob(:"lead/lp4/cutoff")`, a send's
        # level): they stay as knobs of the set, at their values.
        def lost_knob_lines(text)
          code = text.reject { |l| l.start_with?('#') }.join("\n")
          @session.knobs.select { |n, _| left_out?(n) && (Session::Name.path?(n) || @session.on_send?(n)) && names?(code, n) }.flat_map { |n, k|
            whose = @session.whose(n)
            whose = @left_out.key?(whose) ? "track #{whose.inspect}, which is left out" : "#{whose.inspect}, which isn't in the set"
            @warnings << "#{n.inspect} is a knob of #{whose}: what reads it keeps it, at the value it had"
            Writer.instance_method(:knob_lines).bind_call(self, @lit, k)
          }
        end

        # True if Ruby +code+ has the Symbol +name+.
        def names?(code, name)
          code.match?(/(?<![\w:])#{Regexp.escape(name.inspect)}(?![\w\/])/)
        end

        # True if +name+ (a track, or a path under it: :"lead/cutoff") is, or
        # belongs to, a track the text is without.  So is a send
        # (:"keys>verb") whose track or bus the text doesn't have, whatever
        # holds it still: an `untrack`ed track's routes, a `bg` player's.
        def left_out?(name)
          return false unless name.is_a?(Symbol)
          nm = Session::Name[name]
          return !(sends_from?(nm.whose) && @session.bus_definitions.key?(nm.send_to)) if @session.on_send?(nm)
          return false if @left_out.empty?
          @left_out.key?(name) || @left_out.key?(nm.owner)
        end

        # True if the text has the track or bus +name+.
        def sends_from?(name) = (@arrangement.tracks.key?(name) && !@left_out.key?(name)) || @session.bus_definitions.key?(name)

        # The tracks the text has.
        def kept_tracks = @left_out.empty? ? @arrangement.tracks : @arrangement.tracks.except(*@left_out.keys)

        # Runs the block (which prints something of the tracks +names+) and
        # makes what it adds to the problems theirs.  Returns its value.
        def tracks_own(names)
          n = @problems.length
          v = yield
          mine = @problems.slice!(n..)
          return v if mine.nil? || mine.empty?
          names.empty? ? @problems.concat(mine) : names.each { |t| (@track_problems[t] ||= []).concat(mine) }
          v
        end

        def lit(v)
          @lit.literal(v)
        end

        # Knob +knob+'s lines (Writer#knob_lines); a library track's panel
        # knob with a turn queued (a new instrument's knobs land at its
        # launch, while the track line already names it) saves the value it
        # lands at, so the set loads as the track will play (ux-test of live
        # knobs M1b, bug 8: a swap's new instrument loaded at the old one's
        # cutoff).
        def knob_lines(writer, knob)
          c = knob.cell
          # (an inner number that lands with a sound, or its undo, too)
          queued = c && @session.landing_turn(knob)&.first
          if c&.kind == :panel && library_sound?(c.container.name)
            queued = @session.queued_turn_value(knob)
          end
          # (a turn waiting to rebuild the tracks that read the knob as they
          # build: `bind :lead, saw: :phase, as: :warp`, then `turn :warp, 0.25`)
          queued ||= @session.queued_turn_value(knob) if c.nil? && @arrangement.build_knob?(knob.name)
          queued ||= landing_amount(knob) if knob.cable_amount
          super(writer, knob, queued: queued, follow: @followed&.include?(knob), written: saved_against(knob), spec: @session.sound_spec(knob))
        end

        # True if sound +name+ is a library instrument a track plays, printed as
        # its name with what differs, not as code.
        def library_sound?(name) = !!((tr = @arrangement.tracks[name]) && tr.patch && Arrangement::InstrumentPatch.entry_of(tr.patch))

        # The number the printed code writes at inner cell +knob+'s path,
        # which its knob line carries as `written:` (K40 E, knobs fixes 3:
        # a load that finds the code writing another number there lists
        # the line and doesn't apply it), else nil (a panel knob, a
        # session knob): the definition where the code (or a library
        # track's `with`) prints it, else what the code wrote.
        def saved_against(knob)
          c = knob.cell or return nil
          return Filter::FourPole::DEFAULT_DRIVE_MODE if unsaid_mode?(knob)
          return nil unless c.literal? && c.container && @session.saved_sound?(c.container.name)
          library = library_sound?(c.container.name)
          v = (printed_first(knob) unless library) || (library || @placed.include?(knob) ? c.defined : c.written)
          spec = @session.sound_spec(knob)
          return spec.choice(v) if spec.choices? && v.is_a?(Numeric)
          v.is_a?(Numeric) ? v : nil
        end

        # The number the printed code writes at +knob+, one copy of a unison,
        # where that isn't its own: a unison's block prints once, at the first
        # copy's numbers (`p.saw.lp4(600)` for `lp4(600 + i * 300)`), so the
        # others' go in knob lines.  Nil for any other knob, and in a library
        # sound, whose own code runs.
        def printed_first(knob)
          c = knob.cell
          return nil unless c&.container && @session.saved_sound?(c.container.name) && !library_sound?(c.container.name)
          first = c.container.first_copy(knob)&.cell or return nil
          a = @placed.include?(c.container.first_copy(knob)) ? first.defined : first.written
          a if a.is_a?(Numeric) && c.defined.is_a?(Numeric) && (a - c.defined).abs > 1e-9 * [a.abs, 1].max
        end

        # The `turn` lines of library track +name+'s live edits (its
        # container's cells away from their definition, in their units),
        # so `ruby :name` rebuilds what plays (the set document carries
        # them as knob lines; ux-test of live knobs M1b, bug 3).  Empty for
        # other tracks (their code or knob lines hold their values).
        def edit_turns(name)
          c = @session.container?(name) or return []
          unless library_sound?(name)
            # (a track of code: its cells away from the definitions its code
            # printed, which a set carries as knob lines; live knobs M3b)
            return c.knobs.select { |k| k.cell&.container.equal?(c) && k.cell.literal? && !k.follow_source && !at_definition?(k) }.map { |k| "turn #{k.name.inspect}, #{k.typed_text}" }
          end
          c.panel_scan
          c.knobs.select { |k| k.cell&.container.equal?(c) && k.edited? && !k.follow_source }.map { |k| "turn #{k.name.inspect}, #{k.typed_text}" }
        end

        # True for a cell inside a library track's sound (a node's
        # parameter, :"lead/filter/drive", or an unnamed node's,
        # :"lead/lp4/drive"), whose definition the track's `with` prints
        # (Library::Variants.text): it gets no knob line unless it is
        # edited (its live value then loads over the cell the `with`
        # makes).
        def variant_cell?(k)
          c = k.cell or return false
          return false if c.kind == :panel
          return false unless library_sound?(c.container.name)
          # (an unnamed node's too, by its path: live knobs M3b, his K16,
          # "I do want the current values preserved either in the code or
          # as knobs"; before, its edits and update! went unsaved with a
          # warning; a new instrument's value queued for its launch is no
          # edit)
          !Library::Variants.edited?(k, @session)
        end

        # The set's metadata (Session#metadata; Meta), last so the song
        # reads first: the set's own, then each name's in the order it was
        # given, as the `meta` commands that carry it (names without a
        # piece too: what an importer carried is kept).
        def meta_lines
          store = @session.metadata
          return [] if store.empty?
          lines = ['', '# Metadata: what the set and its pieces carry from where they came from (no effect on the sound; help :meta)']
          own = store[nil]
          lines.concat(Meta.statement(nil, own)) unless own.empty?
          store.to_h.reject { |name, _| left_out?(name) }.each { |name, m| lines.concat(Meta.statement(name, m)) }
          lines
        end

        # Tempo, meter, master gain, and quantization.
        def settings
          t = @session.transport
          # The song's base tempo (tempo-3, "bpm = base"); changes made from
          # positions on are performance (takes keep them)
          map = t.tempo_map
          base = map.static? ? t.bpm : (map.base || t.bpm)
          base = base.to_i if base.is_a?(Rational) && base.denominator == 1
          lines = ["bpm #{lit(base)}"]
          # The session key (format 30, seq-key-2): the set's clips are
          # written in keys and play moved into the session's, so every set
          # says its key, C major too (the maintainer: "Always write it");
          # the key in effect now, as knobs save their values now
          lines << t.key.to_ruby
          if map.segments.length > 1
            @warnings << "tempo changes after the start aren't saved (#{map.segments.length - 1}; the base tempo is)"
          end
          bar = t.bar_length(0r)
          unless bar == 1
            r = bar.to_r
            unit = [4, 8, 16, 2, 1, 32].find { |u| (r * u).denominator == 1 }
            if unit
              lines << "meter #{(r * unit).to_i}, #{unit}"
            else
              @problems << "a bar of #{r} whole notes (no meter of 1-32 note units)"
            end
          end
          if t.meters.length > 1
            @warnings << "meter changes after bar 1 aren't saved (#{t.meters.length - 1})"
          end
          if @session.master_gain_post?
            lines << "master_gain #{lit(@session.master_gain)}, post: true"
          elsif @session.master_gain != Session::DEFAULT_MASTER_GAIN
            lines << "master_gain #{lit(@session.master_gain)}"
          end
          lines << "quant #{lit(@arrangement.quant)}" unless @arrangement.quant == 1
          lines
        end

        # What is on the stage (format 47): each picture's line, and one for
        # its effects.  Its knobs have lines of their own.
        def stage_lines
          Stage::Board.of(@session).elements.each_value.reject { |e| e.kind == :code }.flat_map { |e| [e.to_ruby, (e.fx_ruby unless e.fx.empty?)].compact }
        end

        # The session's clocks as header lines (after the knobs their
        # speeds may read; time-automation).
        def clock_lines
          @session.clocks.filter_map do |name, c|
            "clock #{[name.inspect, *c.line_args].join(', ')}"
          rescue ArgumentError => e
            @problems << e.message
            nil
          end
        end

        # The master chain, built again from its block with a fresh mix
        # input named after the block's parameters.
        # A mastering preset prints as `master :club, lufs: -8` (with the
        # block, if any, before it in the chain), a composed library effect
        # as written (`master L.fx.room_smash.limit`).
        def master
          block = @session.master_block
          preset = @session.master_preset
          return ["master #{preset.call_ruby}"] if preset && block.nil?
          return [] unless block
          # (a composed library effect as written: master L.fx.room_smash.limit; format 23)
          if block.is_a?(MB::Sound::Session::MasterRack::Block) && block.effect.is_a?(MB::Sound::Library::Composed)
            return ["master #{block.effect.to_ruby}"]
          end

          source = GraphNode::MixSource.new(channels: @session.channels, sample_rate: 48000)
          chans = source.outputs
          args = block.arity == 0 || block.arity == 1 ? [GraphNode::Channels.new(chans)] : chans
          chain_statement(Session::ChainSounds::MASTER, preset ? [preset.name] : [], preset ? preset.options : {}, block, args, 'master')
        end

        # The buses (Session::Buses), each bus after the bus its output
        # feeds: `bus(:hall, to: :verb) { |sig| ... }` (the chain built once
        # from its block, like the master's), or `bus :drums, to: :master`
        # without a block.
        def buses(only: nil)
          defs = @session.bus_definitions
          order = []
          visit = ->(n) {
            next if order.include?(n) || !defs.key?(n)
            to = defs[n][1]
            visit.(to) unless to == :master
            order << n
          }
          defs.each_key { |n| visit.(n) }
          order.flat_map { |name|
            next [] if only && name != only
            block, to, _description = defs[name]
            kwargs = {}
            kwargs[:to] = to unless to == :master
            # (a plain bus: `bus :drums, to: :master`; bus(:drums) alone reads one)
            next ["bus #{name.inspect}, to: #{lit(to)}"] unless block
            source = GraphNode::MixSource.new(channels: @session.channels, sample_rate: 48000)
            chans = source.outputs
            args = block.arity == 0 || block.arity == 1 ? [GraphNode::Channels.new(chans)] : chans
            chain_statement(name, [name], kwargs, block, args, "bus #{name.inspect}", call: :bus)
          }
        end

        # A player's routing as track options (to:, send:, pre_send:,
        # pre_mute_send:), from Session#route_definitions: send levels as
        # held gains or the knob names they follow.
        def route_options(name, routes)
          r = routes[name] or return {}
          opts = {}
          opts[:to] = r[:to] if r[:to]
          Session::Buses::SEND_KEYWORDS.each do |kw|
            sends = (r[kw] || {}).to_h { |bus, v|
              [bus, send_level(name, bus, v)]
            }
            opts[kw] = sends unless sends.empty?
          end
          opts
        end

        # Level +v+ of the send from +name+ to +bus+ as a line has it: a gain or a
        # knob's name.  One that follows a node (`turn :"keys>verb", lfo`) has
        # the level it was at, and #follow_lines says what it follows.
        def send_level(name, bus, v)
          return v if v.is_a?(Numeric) || v.is_a?(Symbol)

          k = @session.knob_named(Session::Name.send_knob(name, bus))
          (k ? k.value : 0).to_f.clamp(Session::Rows::SEND_RANGE.begin, Session::Rows::SEND_RANGE.end)
        end

        # The sends that no track line says (format 41): those of buses
        # (`feed :slap, :verb, -6.db`), and the muted ones (`mute :"keys>verb"`).
        # The knobs of the rest print only where they have a range or a
        # controller of their own.
        def row_lines(only: nil)
          @knobs.each_value do |k|
            @strip_knobs << k.name if @session.send_named(k.name) && k.cc.nil? && k.spec.range == Session::Rows::SEND_RANGE && !k.spec.param.description
          end
          feeds = @session.bus_sends(saved: true).select { |n, _| only.nil? || n == only }.flat_map { |name, sends|
            sends.map { |bus, v|
              "feed #{name.inspect}, #{bus.inspect}, #{lit(send_level(name, bus, v))}"
            }
          }
          feeds + @session.coming_mutes.map { |from, bus| Session::Name.send_knob(from, bus) }
                .reject { |n| left_out?(n) || (only && @session.whose(n) != only) }.map { |n| "mute #{n.inspect}" }
        end

        # Track +name+'s level and pan as its line's options (format 21,
        # track-strip-2): { level: -11.6.db, pan: -0.3 } for the knobs held
        # away from unity and the center (a turn landing on the next frame
        # counts: Knob#settled_value), their knob lines left out of the
        # header (one at unity or the center needs neither).  A level or
        # pan that moves (a ramp, a follow) or has its own controller or
        # range keeps its knob line, as before.
        def strip_options(name)
          out = {}
          { level: [@session.fader(name), Session::Faders::LEVEL_RANGE, 1.0], pan: [@session.pan_fader(name), Session::Faders::PAN_RANGE, 0.0] }.each do |key, (k, range, center)|
            next if k.nil? || k.cc || k.spec.range != range || k.spec.param.description || cables.any? { |kn, _| kn.equal?(k) }
            v = k.settled_value || (k.moving? ? nil : k.target)
            next if v.nil?
            @strip_knobs << k.name
            next if v == center
            out[key] = key == :level ? Session::Faders.level_value(v) : v.to_f
          end
          out
        end

        def tracks(only: nil)
          routes = @session.route_definitions
          @arrangement.tracks.flat_map { |name, tr|
            next [] if only && name != only
            # (what could be printed of one without code: to mend by hand)
            next (@lost_code || {}).fetch(name, []).flat_map { |l| l.lines(chomp: true) }.map { |l| "# #{l}".rstrip } if left_out?(name)
            @track_text[name] = tracks_own([name]) { track_lines(name, tr, routes) }
          }
        end

        # Track +name+'s own clip and its line, as #tracks printed them.
        def piece_lines(name)
          own = track_clip(@arrangement.tracks[name])
          (own ? @clip_lines[own] || [] : []) + @track_text.fetch(name, [])
        end

        # Track +name+'s lines (+tr+), its effect insert's variables first.
        def track_lines(name, tr, routes)
          opts = {}
          opts[:q] = tr.q if tr.q
          opts[:fade] = tr.fade if tr.fade
          opts[:lead] = tr.lead if tr.lead
          opts[:lead_max] = tr.lead_max if tr.lead_max
          opts[:nudge] = tr.nudge if tr.nudge
          opts[:clock] = tr.clock if tr.clock
          # (the effect insert: library effects by name, blocks built on a
          # stand-in input, #fx_value; Arrangement::Fx)
          fxv, fx_vars = fx_value(tr)
          opts[:fx] = fxv if fxv
          opts.merge!(route_options(name, routes))
          opts.merge!(strip_options(name))
          # (the track's own clip, by its name in the clips above:
          # `track :drums, drums, :tr909`; sidechain(:pump, clip) would
          # play it, so a trigger track with a clip is a track(..., trigger: true))
          own = track_clip(tr)
          clip_text = own ? [@clip_names[own]] : []
          return fx_vars + expanded_lines(name, tr, opts, clip_text, own) if @expand
          fx_vars + if tr.trigger && tr.patch && own.nil? && (opts.keys - %i[q fade nudge]).empty?
            # A trigger track (SidechainMethods#sidechain): its patch as a block
            block_statement(:sidechain, [name], opts, tr.patch, [probe_clip(name, tr)], "trigger track #{name.inspect}", values: definitions(name), copies: held_copies(name))
          elsif tr.patch && (sym = instrument_symbol(tr.patch, name))
            # A library instrument (`track :bass, :dnb_reese`; Arrangement::InstrumentPatch),
            # a kit given settings its knobs don't hold as Ruby (L.kit.tr909.transpose(2))
            opts[:trigger] = true if tr.trigger
            sym = sym.is_a?(Symbol) ? sym.inspect : sym
            ["track #{[name.inspect, *clip_text, sym, *opts.map { |k, v| "#{k}: #{lit(v)}" }].join(', ')}", *bind_lines(name, tr.patch), *fx_bind_lines(name, tr)]
          elsif tr.patch && !tr.patch.respond_to?(:literal_bindings) && (voice = Arrangement::InstrumentPatch.voice_of(tr.patch))
            # A sampler instrument playing the track's clips (`track
            # :drums, sf2(...)`; InstrumentPatch.voice?): printed as given,
            # a font as the preset it plays (`sf2(path, preset: [0, 0])`)
            opts[:trigger] = true if tr.trigger
            voice = voice.instrument if voice.is_a?(Sampler::SF2::Font)
            code = graph_statement(["track #{name.inspect}", *clip_text].join(', '), voice, opts.map { |k, v| "#{k}: #{lit(v)}" })
            [*code, *(code.empty? ? [] : fx_bind_lines(name, tr))]
          elsif tr.patch
            opts[:trigger] = true if tr.trigger
            code = block_statement(:track, [name, *(own ? [own] : [])], opts, tr.patch, [probe_clip(name, tr)], "track #{name.inspect}", values: definitions(name), copies: held_copies(name))
            [*code, *(code.empty? ? [] : build_bind_lines(name, tr.patch) + fx_bind_lines(name, tr))]
          else
            opts[:trigger] = true if tr.trigger
            graph_statement(["track #{name.inspect}", *clip_text].join(', '), tr.graph, opts.map { |k, v| "#{k}: #{lit(v)}" }, values: definitions(name), copies: held_copies(name))
          end
        end

        # The `bind` lines of library track +name+'s bound numbers
        # (`bind :lead, saw: :phase`; format 39, his K100), which give its
        # sound's code the knobs again: the knob lines hold their values.
        def bind_lines(name, patch, bindings = patch.respond_to?(:literal_bindings) ? patch.literal_bindings : [])
          bindings.map { |t, knob|
            own = Session::Name.param(name, t.param).to_sym == knob
            next "bind #{name.inspect}, #{t.param}: #{knob.inspect}" if t.kind == :document && !own
            Arrangement::LiteralBinding.line(name, t, as: own ? nil : knob)
          }
        end

        # .bind_lines for a track written as code: only of the numbers read
        # while its graph builds, which its code prints as numbers (`bind :lead,
        # unison: :mix` prints `unison(3, mix: 0.3)`), so their knobs would
        # move nothing once loaded.  The rest read their knobs in the code.
        def build_bind_lines(name, patch)
          return [] unless patch.respond_to?(:literal_bindings)

          bind_lines(name, patch, patch.literal_bindings.select { |t, _| t.kind == :call && t.build? })
        end

        # .build_bind_lines for the blocks of track +tr+'s effect insert (`bind
        # :o, shape_db: :mix, as: :"o/fx/mix"`).  +nth+ counts the patch's own
        # calls of that name first, and the patch, or the block's place, may be
        # another by now than where the number was bound.
        def fx_bind_lines(name, tr)
          bound = (tr.fx || []).each_with_index.flat_map { |f, i|
            next [] unless f.respond_to?(:literal_bindings)
            f.literal_bindings.filter_map { |t, knob| [t, knob, [:top, Arrangement::Fx::LINK_CALL, i, *Arrangement::LiteralBinding.relative_key(t.key)]] if t.kind == :call && t.build? }
          }
          return [] if bound.empty?

          graph = @arrangement.idle_graph(name)
          roots = graph && UI::Inspect.roots(graph)
          bound.map { |t, knob, key|
            nth = (roots && Arrangement::LiteralBinding.keys_of(roots, t.call_name).index(key)) || t.nth
            Arrangement::LiteralBinding.line(name, t.with(nth: nth), as: knob)
          }
        end

        # Track +tr+'s effect insert as its line's fx: value and the
        # variable lines its blocks need first: [value, lines], value nil
        # for none (or a problem).  Library effects print by name
        # (Arrangement::Fx.set_value), blocks as lambdas built on a
        # stand-in input (#fx_block_code; fx-recipes-1, the maintainer's
        # "Print as Ruby": `fx: [:juno1, ->(sig) { sig.lp4(900) }]`), an
        # anonymous effect rack is a problem.
        def fx_value(tr)
          chain = tr.fx
          return [nil, []] if chain.nil? || chain.empty?

          vars = []
          vals = chain.map { |f|
            v = Arrangement::Fx.link_value(f)
            next v if v

            if Arrangement::Fx.block?(f)
              code, lines = fx_block_code(tr, f)
              vars.concat(lines)
              code
            else
              @problems << "track #{tr.name.inspect}: its fx: has #{Arrangement::Fx.label([f])}, an effect rack without a name (give it one to save it: arack(:name) { |sig| ... })"
              nil
            end
          }
          return [nil, vars] if vals.any?(&:nil?)
          [vals.length == 1 ? vals.first : vals, vars]
        end

        # Effect block +f+ of track +tr+ as Ruby: built once on a stand-in
        # input as a recorded build block (a Call named
        # RubyWriter::LAMBDA, printed `->(sig) { ... }`), exactly as the
        # master's and buses' blocks print (#block_statement), so its
        # literals, locals, and knobs print as the recorder saw them.  The
        # stand-in is a mix input as wide as the Session's mix (else
        # mono, for a block that only takes one channel).  Returns
        # [RubyValue::Code, variable lines], or [nil, []] with a problem
        # naming where the block was written.
        def fx_block_code(tr, f)
          error = nil
          [@session.channels, 1].uniq.each do |width|
            call = GraphNode::Recipe::Call.new(MB::Sound, GraphNode::Recipe::RubyWriter::LAMBDA, [], {}, nil, :build, nil, nil, 0, nil, nil)
            # (a block with bound literals: its own block, built with its
            # knobs given, as #block_statement builds a bound patch)
            inner = f.respond_to?(:patch_block) ? f.patch_block : f
            call.block = inner
            wrapped = GraphNode::Recipe.wrap_block(inner, call)
            outs = GraphNode::MixSource.new(channels: width, sample_rate: 48000).outputs
            input = width == 1 ? outs[0] : GraphNode::Channels.new(outs)
            begin
              as_defined(tr.name) { f.respond_to?(:patch_context) ? f.patch_context { wrapped.call(input) } : wrapped.call(input) }
            rescue StandardError => e
              error = e
              next
            end
            holder = Sequence::Clip.new([])
            holder.instance_variable_set(:@graph_recipe, GraphNode::Recipe::Record.new(holder, call))
            writer = writer_for(holder, {})
            vars, expr = writer.parts
            collect(writer, "track #{tr.name.inspect}'s fx:")
            return [MB::Sound::RubyValue::Code.new(expr.join("\n")), vars]
          end
          @problems << "track #{tr.name.inspect}: its effect insert (#{Arrangement::Fx.label([f], where: true)}) couldn't be built on a stand-in input " \
                       "to save it (#{error.class}: #{error.message.lines.first.to_s.chomp})"
          [nil, []]
        end

        # `wire :lead, riff.stream.echo(1.n8, 3)` for each wired track whose
        # stream prints as Ruby (MIDI::Stream#lineage: a clip's or a MIDI
        # file's, through transforms without blocks); live streams can't be
        # saved, so their line is a comment (takes keep what they played).
        # Loading a set wires its tracks again (at each track's launch
        # point: now, while nothing plays).
        def wire_lines(only: nil)
          @arrangement.wire_definitions.filter_map { |name, w|
            next if (only && name != only) || left_out?(name)
            text = Arrangement::Wire.ruby(w.lineage, clip_text: ->(c) { @clip_names[c] || 'clip' }, lit: @lit)
            if text
              "wire #{name.inspect}, #{text}"
            else
              @warnings << "track #{name.inspect}'s wire (#{w.text}) is a live stream; set documents don't save it"
              "# wire #{name.inspect}, ... (#{w.text}: a live stream, not saved; takes replay it)"
            end
          }
        end

        # The live cables the set keeps, as they will be once the changes
        # queued have landed ([knob, cable, muted]), by track and path, a
        # knob's in the order wired.  One on a console player goes with the
        # player, which sets don't save: a warning.
        def cables
          order = @arrangement.tracks.keys
          @cables ||= @session.cables_to_come.each_with_index.sort_by { |(k, _, _), i|
            [order.index(Session::Name[k.name].owner) || -1, k.name.to_s, i]
          }.map(&:first).reject { |k, _, _| left_out?(k.name) }.select { |k, cb, _|
            next true if (c = k.cell&.container).nil? || @session.saved_sound?(c.name)

            @warnings << "cable #{Session::Name.join(k.name, cb.name).inspect} is on #{c.name.inspect}, a player and not a track; set documents don't save it"
            false
          }
        end

        # The printer of the live cables (Session::WireText), whose #inputs
        # every writer here is given (#writer_for): a node a cable reads
        # prints as the variable it shares.
        def wires
          @wires ||= begin
            @cable_rows = Session::CableRows.new(cables) { |cb| landing_amount(cb.amount) }
            Session::WireText.new(@cable_rows.rows, check: method(:unloadable)) { |node, named| writer_for(node, named, sources: false) }
          end
        end

        # Why a set document can't hold +node+ as a cable's source, or nil:
        # its own document is written and read back, so no `wire` line stops
        # a set from loading.  One that reads files isn't tried (a bundle
        # keeps them).
        def unloadable(node)
          return nil if node.is_a?(GraphNode::Knob) || node.is_a?(GraphNode::Knob::Reader) # (alone it reads as a header line)

          files = Assets.new
          text = GraphIO.dump(node, assets: files)
          GraphIO.load(text) if files.empty?
          nil
        rescue DumpError => e
          e.problems.empty? ? e.message : e.problems.join('; ')
        rescue StandardError => e
          "set documents can't load it: #{e.message.lines.first.to_s.chomp.sub(/\A\(graph document\):\d+: /, '')}"
        end

        # The body's lines +before+ and +after+ the live cables with those
        # between them: a `wire` line each, as it could be typed, in the
        # order they are heard, once every track and bus is there, and before
        # what may name a cable's amount (turns, assignments, scenes).  A
        # source read twice is a variable, from line +above+ on.
        def wired(before, after, above: 0, only: nil, clocks: [])
          return before + after if cables.empty?

          mine = ->(row) { only.nil? || row.to == only || @session.whose(row.to) == only }
          taken = [*@used, *@knobs.keys]
          wires.settle(before + after, taken: taken, rows: wires.rows.select(&mine))
          header = @knobs.each_value.reject { |k| k.cable_amount && default_amount?(k) }.map { |k| k.name.inspect }
          rows = @cable_rows.printed(wires, before + after + clocks + header + wires.code).select(&mine)
          wires.unsaved.each { |path, why| @warnings << "cable #{path.inspect} isn't saved: #{why}" }
          wires.named([*before[0...above], *wires.variables, *before[above..], *wires.lines(rows), *after])
        end

        # True if +code+ reads knob +k+ by name, `knob(:"lead/lp4/cutoff")`:
        # the loader knows only knobs with a `knob` line.
        def read_by_name?(k, code) = code.include?("knob(#{k.name.to_sym.inspect})")

        # A warning for each block that waits for its bar and wires something
        # then: sets don't save scheduled blocks.
        def scheduled_wires
          @session.scheduled.each do |h|
            next unless h.owner == :user && (h.calls?(:wire) || h.calls?(:connect))

            @warnings << "#{h.label} has yet to run and wires something then; set documents don't save scheduled blocks"
          end
        end

        # True for a live cable's amount +k+ (Knob#cable_amount) that its
        # `wire` line says whole, and for one an unwired cable left, unless
        # +code+ names it: they need no `knob` line.
        def amount_said?(k, code)
          k.cable_amount && default_amount?(k) && !Session::CableRows.said?(code, k.name)
        end

        # Where cable amount +k+ ends up once what is queued for it has
        # landed (a turn at a later bar, a new cable's amount), or nil if it
        # keeps moving.
        def landing_amount(k)
          return nil unless k.is_a?(GraphNode::Knob)

          (@session.queued_turn_value(k) || k.queued_state.then { |how, v| how == :hold && v.is_a?(Numeric) ? v : nil })&.to_f
        end

        # True if amount knob +k+ is as its `wire` line makes it (no
        # controller, range, or move of its own), or no cable reads it now.
        def default_amount?(k)
          cb = cables.find { |_, c, _| c.amount.equal?(k) }&.at(1) or return k.cc.nil?
          v = landing_amount(k)
          return false if v.nil? || cables.any? { |kn, _| kn.equal?(k) }

          plain = GraphNode::Knob.new(k.name, nil, param: @session.cable_amount_param(k.name, v, cb.curve))
          knob_lines(@lit, plain).last == knob_lines(@lit, k).last # (after a comment, if it is about to land)
        end

        # The `turn` lines of knobs following a node (format 34; knobs
        # fixes 2, his hardware test's note 14: `turn :"wah/lp4/drive",
        # 3.beat.lfo.at(0..1)` saved as one sampled number): `turn
        # :"wah/lp4/drive", 3.beats.hz.lfo.at(0..1)` after the tracks and
        # wires, a knob followed by name as its name (`turn :cut, :sweep`).
        # Loading turns them again, so the knob follows the same source
        # from the load (a tempo LFO from its start, as a turn starts it).
        # The knob's line then holds its definition (a cell's, else its
        # default), and a cell at its definition has none.  A follow the
        # document can't hold (through a map, like an xfade's; a source
        # without Ruby) is a warning naming the knob and its source, and
        # its knob line keeps the value it had when saved.
        def follow_lines(only: nil)
          links = saved_links(only)
          lines = @knobs.each_value.flat_map { |k|
            next [] if only && @session.whose(k.name) != only
            node, map = k.follow_source
            next [] unless node

            label = GraphNode::Knob.label_of(node)
            if map.is_a?(Session::Links::Link)
              @followed << k if links.include?(k)
              next []
            end
            if map
              @warnings << "#{k.name.inspect} follows #{label} through a mapping set documents can't hold; it saves the value it had"
              next []
            end
            if node.is_a?(GraphNode::Knob)
              unless @knobs[node.name].equal?(node)
                @warnings << "#{k.name.inspect} follows knob #{node.name.inspect}, which the set doesn't save; it saves the value it had"
                next []
              end
              @followed << k
              next ["turn #{k.name.inspect}, #{node.name.inspect}"]
            end

            writer = writer_for(node, {})
            vars, expr = writer.parts
            extra = writer.inputs.keys - (@clip_names || {}).values.map(&:to_s) - writer_given(writer)
            unless writer.problems.empty? && extra.empty?
              why = (writer.problems + extra.map { |n| "#{n} has no recipe" }).uniq.join('; ')
              @warnings << "#{k.name.inspect} follows #{label}, which has no Ruby (#{why}); it saves the value it had"
              next []
            end
            writer.warnings.each { |w| @warnings << "#{k.name.inspect}'s follow: #{w}" }
            @followed << k
            expr = expr.dup
            expr[0] = "turn #{k.name.inspect}, #{expr[0]}"
            vars + expr
          }
          lines + @session.link_lines(links) # (format 42)
        end

        # The set's snapshots (format 45), after everything whose knobs they
        # name.  They read none, so no number needs a line of its own for them.
        def snap_lines
          left = ->(name, gone) {
            whose = gone.map { |n| @session.whose(n) }.uniq
            @warnings << "snap #{name.inspect} is saved without the knobs of #{whose.map(&:inspect).join(', ')}, which #{whose.length == 1 ? "isn't" : "aren't"} in the set"
          }
          moving = ->(name, moves) {
            moves.each { |n, m| @warnings << "snap #{name.inspect}: #{n.inspect} moves by #{m.label}, which a saved snapshot can't hold yet; it saves the number it was at" }
          }
          @session.snap_lines(left, moving) { |n| snap_saved?(n) }
        end

        # True if the text has what knob +name+ of a snapshot belongs to: a
        # track, a bus, the master, or the set itself.
        def snap_saved?(name)
          return false if left_out?(name)
          nm = Session::Name[name]
          return true if nm.plain? || @session.on_send?(nm)
          owner = nm.owner
          kept_tracks.key?(owner) || owner == :master || @session.bus_definitions.key?(owner) || (!@session.knob_named(name).nil? && !@session.container?(owner))
        end

        # The knobs whose links the set saves: inner numbers of library tracks
        # too, which have no knob line at their definitions.
        def saved_links(only)
          @session.knobs.filter_map { |n, k|
            next if left_out?(n) || (only && @session.whose(n) != only)
            lead, = @session.link_of(k) || next
            next k if !left_out?(lead.name) && leads_by_name?(lead)

            @warnings << "#{n.inspect} is linked to #{lead.name.inspect}, which isn't in the set; it saves the value it had"
            nil
          }
        end

        # True if a `link` line that names knob +lead+ links to it: its name is
        # its own, or that of the instrument waiting to take its sound's place,
        # which takes its links as it lands.
        def leads_by_name?(lead)
          now = @session.knob_named(lead.name) or return false
          now.equal?(lead) || @session.heard_view { @session.knob_named(lead.name) }.equal?(lead)
        end

        # The set's controller bindings (live knobs M2; format 32): what
        # `learn` and `assign` bound, as `assign` lines naming the address
        # and the input (`assign :"pad/filter/cutoff", cc: 22, input:
        # "KRONOS"`).  A sound's own cc: stays on its knob line.
        def control_lines(only: nil)
          return [] unless @session.respond_to?(:controls)
          @session.controls.bindings.filter_map { |b|
            next if (only && @session.whose(b.target) != only) || left_out?(b.target.to_sym)
            b.to_ruby
          }
        end

        # The Symbol naming the library instrument +patch+ plays (see
        # Arrangement::InstrumentPatch), if it names it back, its bound
        # numbers in lines of their own (#bind_lines); nil for patch blocks
        # (printed as their blocks, bound numbers and all).
        # A kit entry given settings that the track's knobs don't hold (a
        # transpose, a shuffle) gives its Ruby instead (a String:
        # `L.kit.tr909.transpose(2)`; Library::KitEntry.saved_text), or nil
        # with a problem when a setting has no Ruby (a node).
        # A library track whose definition differs from its entry (its
        # container's panel and named cells: `update!`, a `with` on its
        # line) prints as the entry with those values (a String:
        # `L.inst.init.with(cutoff: 900.0, filter: { drive: 1.99526 })`;
        # Library::Variants.text, live knobs M1b).
        def instrument_symbol(patch, name = nil)
          entry = Arrangement::InstrumentPatch.entry_of(patch) or return nil
          if name && (variant = Library::Variants.text(entry, @session, name))
            return variant
          end
          sym = Arrangement::InstrumentPatch.symbol_for(entry) or return nil
          return sym if entry.given.empty?
          Library::KitEntry.saved_text(entry) || sym
        rescue RubyValue::Unprintable => e
          @problems << "#{entry.head_path}: a setting given to the kit has no Ruby (#{e.message}); give it as a number"
          nil
        end

        # Track +tr+'s own clip (a Clip or Kit, the one before a track
        # clock's view of it), or nil.  Nil too where a clip plays alone
        # (`track :bass, seq(...)` over an instrument's track, which keeps the
        # clip it had aside): two on a line don't load.
        def track_clip(tr)
          return nil if tr.patch.nil? && (tr.graph.is_a?(Sequence::Clip) || tr.graph.is_a?(Sequence::Kit))

          c = tr.clip || tr.laid_by
          return nil unless c.is_a?(Sequence::Clip) || c.is_a?(Sequence::Kit)
          tr.clocked&.each { |src, view| return src if view.equal?(c) }
          c
        end

        # The clip a patch is built from: the track's clip, else the first
        # clip or kit a scene gives it, else an empty one-bar loop.
        def probe_clip(name, tr)
          return tr.clip if tr.clip.is_a?(Sequence::Clip) || tr.clip.is_a?(Sequence::Kit)
          @arrangement.scenes.each_value do |sc|
            v = sc.values[name]
            return v if v.is_a?(Sequence::Clip) || v.is_a?(Sequence::Kit)
          end
          Sequence::Clip.new([], length: 1, loop: true)
        end

        # `name(args, kwargs) { |params| body }` for a block (a patch or
        # the master chain), printed by building it once with +block_args+
        # as a recorded build block: the block runs through
        # Recipe.wrap_block like a synth's lane block, so its locals are
        # read by the recorder's frame capture (no TracePoint, which would
        # make YJIT drop its code while a set plays), and the RubyWriter
        # prints the call with the block's own parameter names.  Seeds come
        # from the save's running random state (see #to_s).  Returns
        # the lines, or none with a problem if the block raised.
        def block_statement(name, args, kwargs, block, block_args, what, values: nil, copies: nil, within: nil, sound: args[0])
          call = GraphNode::Recipe::Call.new(MB::Sound, name, args, kwargs, block, :build, nil, nil, 0, nil, nil)
          # (a track's patch wrapper: its user block, built in its context)
          inner = block.respond_to?(:patch_block) ? block.patch_block : block
          call.block = inner
          wrapped = GraphNode::Recipe.wrap_block(inner, call)
          within ||= block.respond_to?(:patch_context) ? block.method(:patch_context) : ->(&b) { b.call }
          within.call { as_defined(sound) { wrapped.call(*block_args) } }

          # The writer prints objects through their calls: a holder whose
          # recipe is this call prints as the statement
          holder = Sequence::Clip.new([])
          holder.instance_variable_set(:@graph_recipe, GraphNode::Recipe::Record.new(holder, call))
          writer = writer_for(holder, {}, values: values, copies: copies)
          vars, expr = writer.parts
          collect(writer, what)
          vars + expr
        rescue StandardError => e
          @problems << "#{what} couldn't be built to save it (#{e.class}: #{e.message})"
          []
        end

        # Runs the block, which builds code of sound +name+, with the level its
        # reverbs had and what its echoes left out where an old take defined it
        # (Session::Container#reverb_makeup and #echo_dry).
        def as_defined(name, &)
          sound = name.is_a?(Symbol) ? @session.container?(name) : nil
          dry = sound&.echo_dry
          with_echoes = dry ? -> { GraphNode::DelayMethods.with_echo_dry(dry, &) } : -> { yield }
          sound&.reverb_makeup == false ? GraphNode::Reverb.with_makeup(false, &with_echoes) : with_echoes.call
        end

        # #block_statement for the effects of a bus or the master (+sound+ its
        # name), built in its sound as a track's patch is in its own.
        def chain_statement(sound, args, kwargs, block, block_args, what, call: sound)
          block_statement(call, args, kwargs, block, block_args, what, values: definitions(sound), copies: held_copies(sound), sound: sound,
                          within: ->(&b) { Arrangement.building_sound(sound, @session, &b) })
        end

        # `head graph, opts` with the graph's variables first.
        def graph_statement(head, graph, opts, values: nil, copies: nil)
          writer = writer_for(graph, {}, values: values, copies: copies)
          vars, expr = writer.parts
          collect(writer, head)
          expr = expr.dup
          expr[0] = "#{head}, #{expr[0]}"
          expr[-1] = [expr[-1], *opts].join(', ')
          vars + expr
        end

        def writer_for(root, inputs, values: nil, copies: nil, sources: true)
          inputs = wires.inputs.merge(inputs) if sources && @clip_names
          named = (@clip_names || {}).each_with_object({}) { |(obj, n), h| h[n] = obj unless inputs.values.any? { |i| i.equal?(obj) } || root.equal?(obj) }
          GraphNode::Recipe::RubyWriter.new(
            root, inputs: named.merge(inputs.transform_keys(&:to_s)), seeds: @expand ? false : :marked, knob_nodes: @knob_nodes, assets: @assets, values: values, copies: copies
          )
        end

        # The RubyWriter +values:+ hook printing track +name+'s cells at
        # their definitions (Session::Container#definition_values; live
        # knobs M3b, his K14: "the saved document prints each value's
        # definition (what update! set) into the code"), noting in
        # @placed the cells whose definitions the code holds; nil for a
        # track without a container.
        def definitions(name)
          c = @session.container?(name) or return nil
          c.definition_values(@placed)
        end

        # The RubyWriter +copies:+ hook for track +name+
        # (Session::Container#copies_hold?), or nil.
        def held_copies(name) = @session.container?(name)&.method(:copies_hold?)

        # True for the drive_mode switch of a filter made by type
        # (`filter(:lp4, ...)`, `slope: 24`) that sits before the filter
        # since its set is from before format 46: that call has no place for
        # the mode (`lp4` says it), so the switch's knob line does, against
        # the default the code makes when it loads again.
        def unsaid_mode?(k)
          c = k.cell&.container
          return false unless c && Session::Name.ends?(k.name, 'drive_mode') && @arrangement.tracks.key?(c.name)
          c.entries.each_value.any? { |e|
            e.knob.equal?(k) && e.nodes.any? { |n, _| n.is_a?(GraphNode::FourPole) && n.unsaid_drive_mode }
          }
        end

        # True for a cell of a track's sound (a node's parameter,
        # :"a/lp4/cutoff") that plays its definition, which the code
        # printed holds (#definitions): it needs no knob line, and loads at
        # its definition (format 33).  A cell away from its definition, or
        # one with a controller, live cables, or a move under way, keeps
        # its knob line (its live value).
        def at_definition?(k)
          return false if unsaid_mode?(k)
          c = k.cell or return false
          return false unless c.literal? && c.container && @session.saved_sound?(c.container.name)
          return false if k.cc || !k.cables.empty? || printed_first(k)
          # (a follow saved as its turn line: the cell loads at its
          # definition, the turn makes the follow; #follow_lines)
          return c.defined.is_a?(Numeric) if @followed.include?(k)
          return false if k.moving?
          settled = @session.queued_turn_value(k) || k.settled_value
          return false if settled && k.moves_after_next_frame?
          v = settled || k.target
          d = c.defined
          return false unless v.is_a?(Numeric) && d.is_a?(Numeric) && v.to_f == d.to_f
          (c.written.is_a?(Numeric) && c.written.to_f == d.to_f && c.next_written.nil?) || @placed.include?(k)
        end

        # Adds a writer's FIXMEs (problems) and warnings, and complains about
        # free inputs it found.
        def collect(writer, what)
          writer.problems.each { |p| @problems << "#{what}: #{p}" }
          writer.warnings.each { |w| @warnings << "#{what}: #{w}" }
          given = (@clip_names || {}).values
          extra = writer.inputs.keys - given.map(&:to_s) - writer_given(writer)
          extra.each { |n| @problems << "#{what}: uses #{n}, an object without a recipe" }
        end

        def writer_given(writer)
          writer.instance_variable_get(:@given_inputs).keys.map(&:to_s)
        end

        # The clips and kits scenes play, as variables named after their
        # .named names (else clip, clip2, ...), each printed once in the
        # order they were made, referring to the ones before by name.
        def clips
          list = []
          users = Hash.new { |h, k| h[k] = [] }.compare_by_identity # (the tracks that play each)
          @arrangement.scenes.each_value do |sc|
            sc.values.each do |k, v|
              next if left_out?(k)
              users[v] << k if @arrangement.tracks.key?(k)
              list << v if (v.is_a?(Sequence::Clip) || v.is_a?(Sequence::Kit)) && !list.any? { |x| x.equal?(v) }
            end
          end
          # (each track's own clip: the one track, bg, swap, or a scene gave
          # it last, so starting the loaded track plays it; fix-batch-1102b)
          @track_clip_owner = {}.compare_by_identity
          shared = {}.compare_by_identity
          kept_tracks.each do |name, tr|
            v = track_clip(tr) or next
            users[v] << name
            shared[v] = true if @track_clip_owner.key?(v)
            @track_clip_owner[v] ||= name
            list << v unless list.any? { |x| x.equal?(v) }
          end
          # (a clip several tracks play is no one track's: `track :keys,
          # bass, ...` read as keys playing the bass; ux-test of live knobs
          # M1b, friction 6)
          shared.each_key { |v| @track_clip_owner.delete(v) }
          # (the clips wired streams read: `wire :lead, riff.stream.echo(...)`)
          @arrangement.wire_definitions.each do |name, w|
            next if left_out?(name)
            root = w.lineage&.root
            v = root.is_a?(MIDI::ClipSource) ? root.clip : nil
            users[v] << name if v
            list << v if v && !list.any? { |x| x.equal?(v) }
          end
          # (the session's captures, oldest first: a capture lives in
          # `captures` whether or not a track still plays it; knobs fixes 2,
          # his hardware test: a captured clip missing after loading the set)
          @arrangement.captures.each_value do |v|
            list << v if (v.is_a?(Sequence::Clip) || v.is_a?(Sequence::Kit)) && !list.any? { |x| x.equal?(v) }
          end
          # (a track's generator clip in the place of the clip it was built
          # from, so a loaded set's clips keep their order; Generators.track_clip)
          list = list.each_with_index.sort_by { |c, i| [GraphNode::Recipe.call_of(Library::Generators.given_clip(c) || c)&.seq || 0, i] }.map(&:first)

          @clip_names = {}.compare_by_identity
          # (unnamed ones a track holds after the track: `drums = L.gen.beat.techno(seed: 5)`)
          list.each { |c| @clip_names[c] = unique(c.respond_to?(:name) && c.name ? c.name.to_s : (@track_clip_owner[c] || 'clip').to_s) }

          # (each clip's lines, for #piece too)
          @clip_lines = {}.compare_by_identity
          list.flat_map { |c|
            name = @clip_names[c]
            writer = writer_for(c, {})
            vars, expr = writer.parts
            tracks_own(users[c].uniq) { collect(writer, "clip #{name}") }
            expr = expr.dup
            expr[0] = "#{name} = #{expr[0]}"
            @clip_lines[c] = vars + expr
          }
        end

        # The `playing` line (format 36; knobs fixes 2, his "sets save
        # their playing state"): the tracks playing (after the changes
        # queued), so the loaded set's next start plays them; with none
        # playing, the ones a loaded set would still start
        # (Arrangement#start_tracks).  None while a flow plays: the set
        # saves the flow, and a start plays it.
        def playing_lines
          pb = @arrangement.playback
          return [] if pb && !pb.ended?
          names = @arrangement.tracks.keys.select { |n| @arrangement.clip_playing?(n) }
          names = @arrangement.start_tracks if names.empty?
          names = names.reject { |n| left_out?(n) }
          names.empty? ? [] : ["playing #{names.map(&:inspect).join(', ')}"]
        end

        # The `captures` line (format 35): the session's captures by name,
        # each the clip variable #clips printed (`captures lead_1: lead_1,
        # lead_2: lead_2`), so a loaded set has them in `captures` again,
        # whether or not a track plays them.  Empty without captures.
        def capture_lines
          pairs = @arrangement.captures.filter_map { |k, v| (n = @clip_names[v]) && "#{RubyValue.key(k)} #{n}" }
          return [] if pairs.empty?
          line = "captures #{pairs.join(', ')}"
          return [line] if line.length <= 120
          ['captures(', *pairs.map { |p| "  #{p}," }, ')']
        end

        def unique(name)
          base = name.gsub(/[^a-zA-Z0-9_]/, '_').sub(/\A_+/, '').downcase
          base = "c_#{base}" unless base.match?(/\A[a-z_]/)
          base = "#{base}_" if GraphNode::Recipe::RubyWriter::KEYWORDS.include?(base)
          n = base
          i = 2
          while @used.include?(n)
            n = "#{base}#{i}"
            i += 1
          end
          @used << n
          n
        end

        def scenes
          @arrangement.scenes.flat_map { |name, sc|
            parts = [name.inspect]
            # (a track's knob values as its track hash, `drums: { clip:
            # beat, energy: 0.8 }`: Arrangement.track_hash_pairs;
            # form-knobs-1)
            pairs = Arrangement.track_hash_pairs(sc.values.reject { |k, _| left_out?(k) }, @session) { |o| @arrangement.tracks.key?(o) }
            pairs.each do |k, v|
              text = v.is_a?(Hash) && @arrangement.tracks.key?(k) ? "{ #{v.map { |p, pv| "#{@lit.key_text(p)} #{scene_value(name, k, pv)}" }.join(', ')} }" : scene_value(name, k, v)
              parts << "#{@lit.key_text(k)} #{text}"
            end
            parts << "q: #{lit(sc.q)}" if sc.q
            parts << "fade: #{lit(sc.fade)}" if sc.fade
            parts << "others: #{lit(sc.others)}" unless sc.others == :stop
            block = sc.block && scene_block(name, sc.block)
            block ? "scene(#{parts.join(', ')}) #{block}".lines(chomp: true) : ["scene #{parts.join(', ')}"]
          }
        end

        # A scene block's text, if the set-document loader can run it
        # (Loader::SCENE_COMMANDS: `{ meter 2, 4 }`, `{ |t| bg :riser, ... }`),
        # else nil after MB::Sound.live_error (raising DumpError in scripts
        # and specs; in live mode a warning, and the scene is saved
        # without its block).
        def scene_block(name, block)
          src = GraphNode::Recipe.block_source(block, :scene)
          problem =
            if src.nil?
              "its source wasn't found"
            elsif !(outer = GraphNode::Recipe.outer_locals(block, src)).empty?
              "it uses #{outer.join(', ')} from the code around it"
            elsif (gone = @left_out.keys.find { |n| src.match?(/(?::["']?|["'])#{Regexp.escape(n.to_s)}(?!\w)|(?<![\w:])#{Regexp.escape(n.to_s)}: /) })
              "it names track #{gone.inspect}, which is left out"
            else
              Loader.scene_block_problem(src)
            end
          return dedent(src) unless problem

          # (once: a set without some track is made twice)
          MB::Sound.live_error(DumpError.new("scene #{name.inspect}'s block can't be saved: #{problem}")) unless (@said_scenes ||= {})[name] == problem
          @said_scenes[name] = problem
          @warnings << "scene #{name.inspect}'s block was left out (#{problem})"
          nil
        end

        # +text+ with the lines after the first moved left by the last
        # line's indentation (a block's source keeps its file's indents).
        def dedent(text)
          lines = text.lines(chomp: true)
          return text if lines.length < 2
          cut = lines.last[/\A */].length
          ([lines.first] + lines[1..].map { |l| l.start_with?(' ' * cut) ? l[cut..] : l.lstrip }).join("\n")
        end

        def scene_value(scene, key, v)
          return @clip_names[v] if @clip_names&.key?(v)
          if GraphNode::Recipe.graph_object?(v)
            @problems << "scene #{scene.inspect}: #{key} follows a graph node, which set documents can't hold yet"
            return 'nil'
          end
          lit(v)
        end

        def mute_groups(only: nil)
          @session.mute_groups.filter_map { |g, names|
            next if only && g != only
            names = names.reject { |n| left_out?(n) }
            next if names.empty? && !@left_out.empty?
            "mutes #{[g, *names].map(&:inspect).join(', ')}"
          }
        end

        def sections
          @arrangement.sections.map { |name, s|
            parts = [name.inspect, Form.ruby_value(s.length), *kept_knobs(s).options(@session).map { |k, v| Form.option_text(k, v) }]
            "section #{parts.join(', ')}"
          }
        end

        # Section +s+ without the knob values of tracks left out.
        def kept_knobs(s)
          return s if s.knobs.none? { |k, _| left_out?(k) }
          s.with(knobs: s.knobs.reject { |k, _| left_out?(k) })
        end

        def form
          f = @arrangement.playback&.form || @arrangement.last_form
          return [] unless f

          # (in the set's Session: section knob values of its tracks print as
          # track hashes, Form.knob_options)
          text = Session.with_context_fields(session: @session) { f.sections.each_value.none? { |s| s.knobs.any? { |k, _| left_out?(k) } } ? f.to_ruby : Form.new(sections: f.sections.transform_values { |s| kept_knobs(s) }, order: f.order, phrase_fills: f.phrase_fills).to_ruby }
          @problems << "the flow has a goto Proc (code), which set documents can't hold" if text.include?('->(f)')
          text.lines(chomp: true)
        end
      end
    end
  end
end

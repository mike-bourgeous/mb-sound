module MB
  module Sound
    module Library
      # A track's sound as a library entry (library-save-track-1,
      # 2026-12-13; the maintainer wants to tune and create library presets
      # by hand, with a control surface's "hold to save" and "save over"):
      # the library instrument a track plays (a graph document entry) and
      # the values its knobs hold now (TrackKnobs made one knob per param
      # the patch leaves out: `:"bass/cutoff"`).
      #
      #     Library::TrackSound.entry(:bass)            # => the Entry it plays
      #     Library::TrackSound.save(:bass, bump: true) # :clean_reese_v2 on the save shelf
      #     Library::TrackSound.step(entry, 1)          # the next entry of its kind on its shelf
      #
      # The console's `save :name, :bass` and `save! :name, :bass` save
      # through #save (Saving.save).  What differs from the sound's
      # definition, and putting it back, are every track's: `compare`,
      # `revert`, and `update!` on its container (live knobs M1b;
      # Session::SoundEdits).
      module TrackSound
        module_function

        # The Library::Entry track +track+ (a Symbol) plays in +session+, or
        # nil (a patch block, a graph, no such track).
        def entry(track, session: Session.current)
          tr = session.arrangement.tracks[Session::Name[track].symbol] or return nil
          Arrangement::InstrumentPatch.entry_of(tr.patch)
        end

        # The entry track +track+ plays, if it is a graph document the
        # track's knobs can be saved into; else raises ArgumentError saying
        # why, naming +verb+ (the command).
        def document_entry(track, verb: 'save', session: Session.current)
          tr = session.arrangement.tracks[Session::Name[track].symbol]
          raise ArgumentError, "#{verb}: no track #{track.inspect}#{GraphIO.suggest(track, session.arrangement.tracks.keys)}" unless tr
          e = Arrangement::InstrumentPatch.entry_of(tr.patch)
          unless e
            raise ArgumentError, "#{verb}: track #{track.inspect} plays its own patch, not a library instrument " \
                                 "(save :my_set, set keeps it with its knobs; a fitted sound saves with save_fit #{track.inspect})"
          end
          unless e.family == :preset && e.settings.is_a?(Hash) && e.settings[:document] && e.location
            raise ArgumentError, "#{verb}: track #{track.inspect} plays #{e.label}, which has no graph document to save its " \
                                 "knobs into (only graph document instruments save from a track for now)"
          end
          e
        end

        # [[Param, Knob], ...] for entry +e+'s params on track +track+.
        def knobs(track, e, session)
          ps = e.params
          (ps.is_a?(Hash) ? ps.values : Array(ps)).filter_map { |p|
            k = session.knobs[Session::Name.param(track.to_sym, p.name)]
            [p, k] if k && k.latest_value.is_a?(Numeric)
          }
        end

        # The graph document text of track +track+'s sound: its entry's
        # document with each param's value set to its knob's (as save_fit
        # writes a fit: FitPatch.retext), named +name+, and a `tuned_from:`
        # in its descriptive metadata ({ name:, shelf:, mb_sound: }: which
        # entry it was tuned from, never read to build anything).  Returns
        # [text, changed ({ param => [from, to] }), entry].
        def text(track, name, session: Session.current)
          e = document_entry(track, session: session)
          # (the edits, also while COMPARE plays without them)
          values = GraphNode::Knob.as_edited { knobs(track, e, session).to_h { |p, k| [p.name, k.latest_value] } }
          text, changed = entry_text(e, values, name)
          [text, changed, e]
        end

        # Graph document entry +e+'s document text with its params' values
        # set to +values+ ({ param => number }), named +name+, its
        # descriptive metadata kept and `tuned_from:` added (see #text).
        # Returns [text, changed].
        def entry_text(e, values, name)
          source = Former.track_document(e) # (a sound tuned again since, on an older set's track: its old numbers)
          text, changed, = FitPatch.retext(source, values)
          meta = GraphIO.parse(source).meta.without(*GraphIO::Document::STAMP_KEYS, :tuned).to_h.dup
          meta[:tuned_from] = { name: e.name, shelf: e.shelf.name, mb_sound: GraphIO.library_version }
          stamp = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
          [FitPatch.rewrite_meta(text, name: name.to_s, saved: stamp, meta: meta), changed]
        end

        # The names a saved document refuses (graph_io's loader): every
        # param of +text+ loads under its name, none is named like one of
        # its inputs, and the document parses and loads (reading its assets
        # from +base_dir+, its bundle's).  Raises
        # ArgumentError naming what to rename, before anything is written.
        def check(text, name, base_dir: nil)
          doc = GraphIO.parse(text)
          clash = doc.params.keys & doc.inputs
          raise ArgumentError, "#{name}: param #{clash.map(&:inspect).join(', ')} has the name of the document's input; rename it" unless clash.empty?
          types = doc.respond_to?(:input_types) ? doc.input_types : {}
          stub = doc.inputs.to_h { |i|
            notes = (types[i] || (i == :midi ? :notes : :audio)) == :notes
            [i, notes ? MB::Sound.seq(MB::Sound::C2.n4, key: nil).loop : ArrayInput.new(data: [Numo::SFloat.zeros(1)])] # (C2: GM's kick, for kits)
          }
          GraphIO.load(text, inputs: stub, base_dir: base_dir)
          true
        rescue GraphIO::LoadError => e
          raise ArgumentError, "#{name}: the document would not load (#{e.message.sub(/\A.*?:\d+: /, '')}); nothing was saved"
        end

        # Saves track +track+'s sound (see #text) as preset +name+ (nil:
        # the entry's own name, so +replace+ saves over it and +bump+ saves
        # its next version) on the save shelf (Library.save_shelf), then
        # plays it on the track (#play_saved), with Saving's rules: never replaces unless +replace+ (save!), +bump+
        # picks the next free version (+bump: :always+ a name no entry has,
        # a shipped one included: "save as new" never shadows a shipped
        # preset), a shipped preset is never written (a
        # save under its name goes to the save shelf and shadows it), the
        # user shelf commits, a take replay writes nothing.  Prints what
        # happened; returns the path or nil.
        def save(track, name = nil, replace: false, bump: false, session: Session.current)
          verb = replace ? 'save!' : 'save'
          e = document_entry(track, verb: verb, session: session)
          name = (name || e.name).to_sym
          path = Saving.save_text(name, replace: replace, bump: bump) { |as|
            text, changed, = text(track, as, session: session)
            check(text, as, base_dir: File.dirname(e.location))
            [text, e, changed, unkept(track, session)]
          }
          say_version(track, session) if path
          play_saved(track, path, session) if path
          path
        rescue ArgumentError => err
          raise if err.message.start_with?('Not saved: ') # (Saving.save_text said so)
          MB::Sound.live_error(ArgumentError.new("Not saved: #{err.message}"))
        end

        # (Session::Versions)
        def say_version(track, session) = session.version_saved([track.to_sym])&.then { |line| puts line }

        # True if track +track+ plays a patch block of your own: no library
        # entry, no fitted sound (`tune`), a block that takes its clip.
        def own_code?(track, session: Session.current)
          tr = session.arrangement.tracks[track.to_sym] or return false
          tr.patch.is_a?(Proc) && !tr.patch.respond_to?(:literal_bindings) && entry(track, session: session).nil?
        end

        # Saves track +track+'s own code as instrument +name+ (library-source-1,
        # 2026-12-24: "personas can build their own sounds"): its block built
        # once on a stand-in clip, written as a graph document whose `param`
        # lines are the block's, at the track's knobs' values now.  Saving's
        # rules (Saving.save); then the track plays it (#play_saved).
        # Returns the path or nil.
        def save_code(track, name, replace: false, bump: false, session: Session.current, **options)
          clip = MB::Sound.seq(MB::Sound::C2.n4, key: nil).loop
          patch = session.arrangement.tracks[track.to_sym].patch
          patch = patch.counted_patch if patch.respond_to?(:counted_patch) # (the block itself: numbers for its params, not the track's knobs)
          params = {}
          # (the newest code's knobs, also while it waits for its bar, and
          # the edits, also while COMPARE plays without them)
          graph, left = session.meant {
            GraphNode::Knob.as_edited {
              value = ->(p) {
                k = session.knob_named(Session::Name.param(track.to_sym, p.name))
                v = k&.latest_value
                # (none yet, or the code's new number still waits for its bar)
                v = MB::Sound::Param.magnitude(p.default) unless v.is_a?(Numeric) && MB::Sound::Param.magnitude(k.spec.default) == MB::Sound::Param.magnitude(p.default)
                params[p.name] = { value: v, param: p }
                v
              }
              [MB::Sound.keeping_random_state { Session.with_context_fields(patch_track: nil, params_declared: value) { patch.call(clip) } },
               # (what the code waiting for its bar replaces isn't an edit of it)
               session.queued(track.to_sym).empty? ? unkept(track, session) : []]
            }
          }
          check_code(name, graph, clip, params)
          fx = session.arrangement.tracks[track.to_sym].fx
          left += ["its effect (fx #{track.inspect})"] unless fx.nil? || Array(fx).empty?
          path = Saving.save(name, graph, replace: replace, bump: bump, inputs: { midi: clip }, params: params, kind: :synth, **options)
          return nil unless path
          warn "#{name} doesn't have #{left.join(', ')} (what was turned or wired inside the sound goes in its code)" unless left.empty?
          say_version(track, session)
          play_saved(track, path, session)
          path
        rescue ArgumentError => err
          raise if err.message.start_with?('Not saved: ')
          MB::Sound.live_error(ArgumentError.new("Not saved: #{err.message}"))
        end

        # Raises ArgumentError when the document #save_code would write
        # wouldn't load again, before a good preset is replaced with it.
        # (What can't be written at all is Saving.save's to say.)
        def check_code(name, graph, clip, params)
          bad = params.keys.reject { |n| n.match?(/\A[a-z_][a-z0-9_]*\z/) && Prism.parse("#{n} = 1; #{n}").success? }
          raise ArgumentError, "param #{bad.map(&:inspect).join(', ')}: a param's name is a variable's, in small letters; rename it" unless bad.empty?
          raise ArgumentError, "param :midi has the name of the document's input; rename it" if params.key?(:midi)
          assets = GraphIO::Assets.new
          text = begin
            GraphIO.dump(graph, name: name.to_s, inputs: { midi: clip }, params: params, kind: :synth, assets: assets)
          rescue GraphIO::DumpError
            return
          end
          check(text, name) if assets.empty? # (a bundle's files aren't there to load yet)
        end

        # Gives track +track+ the entry saved at +path+ (as save_fit plays
        # the fit it saved): one undo step; its knobs start at the saved
        # values, which they hold, so it sounds the same, and #diff against
        # what it plays is empty.  While COMPARE is on, it stays on and
        # what is heard stays.
        def play_saved(track, path, session)
          saved = Library.index.entries(family: :preset, shadowed: true).find { |x|
            x.location && File.expand_path(x.location.to_s) == File.expand_path(path)
          }
          return saved unless saved

          play = -> { Session.with_context(session: session) { MB::Sound.track(track.to_sym, saved) } }
          # (a designed track: the entry plays what it plays now, so its
          # re-run keeps every edit and says nothing; Container#same_sound)
          c = session.container_track(track.to_sym)
          c ? c.same_sound(&play) : play.call
          saved
        end

        # What a save of track +track+ leaves out of the entry, which keeps
        # its panel's values (inner edits in a save are M1b's `with`): the
        # paths of its designed sound's inner edits and of its live cables
        # (["filter/drive", "cutoff/lfo"]); empty when it isn't designed.
        def unkept(track, session)
          c = session.container_track(track.to_sym) or return []
          c.knobs.flat_map { |k|
            cell = k.cell
            next [] unless cell&.container.equal?(c)
            rel = MB::Sound::Session::Name.below(k.name, track)
            v = GraphNode::Knob.as_edited { k.latest_value }
            inner = cell.kind != :panel && v.is_a?(Numeric) && (v - cell.written.to_f).abs > 1e-9 * [v.abs, 1.0].max
            [*(inner ? [rel] : []), *k.cables.map { |cb| "#{rel}/#{cb.name}" }]
          }.uniq
        end

        # The entry +by+ places after +entry+ (negative: before) among the
        # entries of its kind on its shelf, by name, wrapping around; for a
        # control surface's next and previous keys.
        def step(entry, by = 1)
          list = Library.index.entries(kind: entry.kind, shadowed: true).select { |x| x.shelf.name == entry.shelf.name }
                        .uniq { |x| [x.family, x.name] }.sort_by { |x| [x.name.to_s, x.family.to_s] }
          i = list.index { |x| x.name == entry.name && x.family == entry.family } or return entry
          list[(i + by) % list.length]
        end
      end
    end
  end
end

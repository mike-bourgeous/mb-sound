module MB
  module Sound
    class Arrangement
      # A stream wired into a track (see Wires): the MIDI::Stream, its
      # +text+ for listings (Ruby when the stream knows how it was made,
      # MIDI::Stream#lineage, else a description), and its +lineage+ (nil
      # for live streams, which set documents can't save).
      class Wire < Data.define(:stream, :text, :lineage)
        # True if +input+ (an `arm ..., input:` value) is a stream to wire
        # rather than a MIDI input name (nil, a Symbol, or a String naming
        # a device).
        def self.stream?(input)
          !(input.nil? || input.is_a?(Symbol) || input.is_a?(String) || input.is_a?(Integer))
        end

        # The Wire of +obj+ (anything MIDI::Stream.for takes), or nil after
        # MB::Sound.live_error for what isn't a stream (a Clip, a Kit, or
        # an unattached transform chain, with what to write instead).
        # +what+ names the command for the error.
        def self.of(obj, what = 'wire')
          hint =
            case obj
            when Sequence::Clip, Sequence::Kit
              "#{what} takes a MIDI stream; a clip plays on a track's instrument with swap :name, clip (bg :name, clip starts a stopped track), " \
                'and wire :name, clip.stream plays it as a stream'
            when MIDI::Transform::Spec
              "#{what} takes a MIDI stream; apply the chain to one: midi.through(#{obj}) (live input) or riff.stream.through(#{obj})"
            end
          return MB::Sound.live_error(ArgumentError.new(hint)) if hint

          stream = begin
                     MIDI::Stream.for(obj)
                   rescue ArgumentError
                     return MB::Sound.live_error(ArgumentError.new("#{what} takes a MIDI stream (midi.arp(:up), riff.stream.echo(1.n8, 3), midi_file('x.mid'); got #{obj.inspect[0, 80]})"))
                   end
          new(stream: stream, text: text(stream), lineage: stream.lineage)
        end

        # +stream+ as text: Ruby from its lineage (clips by their names),
        # else "live" and what it is.  +clip_text+ gives a root clip's
        # text, +lit+ (a Recipe::RubyWriter) the arguments'.
        def self.text(stream, clip_text: nil, lit: nil)
          ruby(stream.lineage, clip_text: clip_text, lit: lit) || named_input_text(stream) || "live #{stream}"
        end

        # "live midi("name")" (and its transforms) for a stream of a named
        # live input (ux-friction-5: `wires` said "live MIDI Stream" for
        # the maintainer's `wire :piano, midi('jack-keyboard')`), else nil.
        def self.named_input_text(stream)
          text = input_text(stream) and "live #{text}"
        end

        # `midi("a").arp(:up)` for a stream of a named live input,
        # `midi("a").merge(midi("b"))` for merged ones (a merged stream
        # with a lineage by its Ruby), or nil when a root is anything else.
        def self.input_text(stream)
          source = stream.source
          case source
          when MIDI::Transform::Merge
            texts = source.inputs.map { |s| input_text(s) || ruby(s.lineage) }
            texts.include?(nil) ? nil : "#{texts.first}.merge(#{texts.drop(1).join(', ')})"
          when MIDI::Transform
            text = input_text(source.parent) and "#{text}.#{source}"
          when Session::MidiInput::Tap
            Session::DeviceWires.source_text(source.hub.name) if source.hub.name.is_a?(String)
          end
        end

        # The sources +stream+ reads at its roots, through its transforms
        # (a merge has several).
        def self.roots(stream)
          source = stream.source
          case source
          when MIDI::Transform::Merge then source.inputs.flat_map { |s| roots(s) }
          when MIDI::Transform then roots(source.parent)
          else [source]
          end
        end

        # Lineage +lineage+ as Ruby that makes the stream again
        # (`riff.stream.echo(1.n8, 3)`, `midi_file("x.mid").arp(:up)`), or
        # nil if it has none or an argument doesn't print.
        def self.ruby(lineage, clip_text: nil, lit: nil)
          return nil if lineage.nil?
          lit ||= GraphNode::Recipe::RubyWriter.new(nil)
          clip_text ||= ->(c) { c.respond_to?(:name) && c.name ? c.name.to_s : 'clip' }
          root = lineage.root
          base =
            case root
            when MIDI::ClipSource
              "#{clip_text.call(root.clip)}.stream#{root.channel.zero? ? '' : "(channel: #{MIDI::Channel.show(root.channel)})"}"
            when MIDI::FileSource
              name = root.midi_file.filename
              return nil unless name.is_a?(String)
              "midi_file(#{name.inspect}#{', loop: true' if root.loop?})"
            end
          return nil if base.nil?

          steps = lineage.steps.map { |name, args, kwargs|
            parts = args.map { |a| lit.literal(a) } + kwargs.map { |k, v| "#{lit.key_text(k)} #{lit.literal(v)}" }
            "#{name}#{"(#{parts.join(', ')})" unless parts.empty?}"
          }
          text = [base, *steps].join('.')
          text.include?("\u0003") ? nil : text # (an argument printed as a FIXME)
        end

        def to_s = text
      end

      # Streams wired into tracks (design/notes/arrangement.md, Wires;
      # maintainer 2026-11-01: "wire + arm for now, but with stream as
      # track source saved for later"): `wire :lead, midi.arp(:up)` arms
      # :lead on its own MIDI input (Session::Name.wire, :"lead/wire")
      # that the stream plays into from the track's launch point, so the
      # track's patch plays the stream exactly as it plays live input, and
      # `rec`/`capture` record it.  The
      # track's clip plays on beside it (`stop :lead` stops the clip;
      # `unwire :lead` the stream).  Each command is one undo step;
      # takes replay the stream's events from their MIDI log.
      module Wires
        # Wires +stream+ (a MIDI::Stream or anything MIDI::Stream.for
        # takes: `midi.arp(:up)`, a clip's `riff.stream.echo(1.n8, 3)`, a
        # MIDI file's `midi_file('x.mid')`) into track +name+ at its launch
        # point (+on:+, +in:+, +at:+, else its +q:+ or the set's quant; now
        # when nothing plays), replacing a stream wired before (the
        # monitor plays on).  +monitor: false+ records it without playing
        # it.  Returns the :wire journal entry.
        def wire(name = nil, stream = nil, monitor: true, at: nil, on: nil, in: nil)
          point = LaunchPoint.of(binding) or return nil
          unless name.is_a?(Symbol)
            # (ux-friction-1 round 2: the maintainer's `wire 2, :keys`, for
            # the keyboard pane to play player 2's sound)
            # (ux-friction-5: his bare `connect`, looking for how to connect
            # a MIDI device)
            if name.nil?
              return MB::Sound.live_error(ArgumentError.new(
                'wire (also connect) needs what to wire: a MIDI device into the keyboard (which plays the armed tracks: arm :x; else its default patch): ' \
                'wire midi("name"); into one track: wire :lead, midi("name") or arm :lead, input: "name"; a stream: wire :lead, midi.arp(:up); midi_ports lists the devices'
              ))
            end
            keys = name.is_a?(Integer) ? "; the keyboard pane plays armed tracks: arm :x (a track: track(:x) { |v| v.hz.ramp }); a numbered player plays no notes" : ''
            return MB::Sound.live_error(ArgumentError.new("wire takes a track name and a stream: wire :lead, midi.arp(:up) (got #{name.inspect[0, 60]})#{keys}"))
          end
          if stream.nil?
            return MB::Sound.live_error(ArgumentError.new("wire #{name.inspect}, stream: give the stream (midi.arp(:up), riff.stream.echo(1.n8, 3)); unwire #{name.inspect} stops one"))
          end
          if stream.is_a?(Symbol) && tracks.key?(stream)
            return MB::Sound.live_error(ArgumentError.new(track_to_track_message(name, stream)))
          end
          if stream.is_a?(Symbol) || stream.is_a?(String)
            return MB::Sound.live_error(ArgumentError.new("wire #{name.inspect} takes a stream; a named MIDI input is arm #{name.inspect}, input: #{stream.inspect}"))
          end
          if stream.is_a?(Sequence::Clip) || stream.is_a?(Sequence::Kit)
            what = stream.is_a?(Sequence::Kit) ? 'kit' : 'clip'
            return MB::Sound.live_error(ArgumentError.new(
              "wire takes a MIDI stream; a #{what} plays on #{name.inspect}'s instrument with swap #{name.inspect}, #{what} " \
              "(bg #{name.inspect}, #{what} starts a stopped track)#{what == 'clip' ? ", and wire #{name.inspect}, clip.stream plays it as a stream" : ''}"
            ))
          end
          tr = recording_track(name, wire: true) or return nil
          w = Wire.of(stream, "wire #{name.inspect},") or return nil

          wc = nil
          @session.command("wire #{name.inspect}") {
            before = undo_state
            time = resolve(tr.q || @quant, tr, point)
            _, wc = arm_now(tr, monitor: monitor, input: nil, wire: w, time: time)
            @session.note_undo_extra(self, before, undo_state)
          }
          @session.journal[wc.seq]
        end

        # Stops the streams wired into tracks +names+ (every wired track if
        # none are named) at each track's launch point (+on:+, +in:+,
        # +at:+), disarming them (their monitors stop; notes the stream
        # held end there).  Returns the :unwire journal entries (one, or an
        # Array).
        def unwire(*names, at: nil, on: nil, in: nil)
          point = LaunchPoint.of(binding) or return nil
          names = names.flatten
          wired = arms.select { |_, a| a.wired? }
          names = wired.keys if names.empty?
          return [] if names.empty?
          unless (missing = names.reject { |n| wired.key?(n) }).empty?
            list = wired.empty? ? 'nothing is wired' : "wired: #{wired.keys.map(&:inspect).join(', ')}"
            return MB::Sound.live_error(ArgumentError.new("No stream is wired into #{missing.map(&:inspect).join(', ')} (#{list})#{unwire_hint(missing, wired)}"))
          end

          entries = nil
          @session.command("unwire #{names.map(&:inspect).join(', ')}") {
            before = undo_state
            entries = names.map { |n|
              tr = tracks[n]
              time = tr ? resolve(tr.q || @quant, tr, point) : @session.now
              disarm_now(n, time).last
            }
            @session.note_undo_extra(self, before, undo_state)
          }
          entries = entries.map { |c| @session.journal[c.seq] }
          entries.length == 1 ? entries.first : entries
        end

        # What #unwire adds for names +missing+ that nothing is wired into
        # (sf2-friction-1: the maintainer's `unwire :ride`, `unwire
        # :sub_Swell`, `unwire :sub_swell` on armed tracks, then his note
        # "how does one disarm?"): an armed track points at disarm, a name
        # that is no track gets a did-you-mean among the tracks, else one
        # among the wired tracks.
        def unwire_hint(missing, wired)
          first = missing.first
          armed = missing.select { |n| arms.key?(n) }
          return "; #{armed.map(&:inspect).join(', ')} #{armed.length == 1 ? 'is' : 'are'} armed from the keyboard: disarm #{armed.map(&:inspect).join(', ')} takes the keys off" unless armed.empty?
          if (k = @session.knob_called(first)) && k.mode == :follow
            return "; it follows what `turn` gave it until you turn it to a number (turn #{k.name.inspect}, #{k.typed_text(MB::M.sigfigs(k.stepped_value(k.latest_value), 4))}) or undo"
          end
          return Form.suggest(first, tracks.keys) unless tracks.key?(first) || first.to_s.empty?
          Form.suggest(first, wired.keys)
        end

        # What #wire says when given two track names (ux-friction-9: the
        # maintainer's `wire :bass, :bass2`, then `bg :bass2` with the
        # generator :bass played, layering the two basses): a track plays
        # no stream others can read, so the same notes come from the same
        # clip, named from whichever track has one.
        def track_to_track_message(name, other)
          from, to = [[name, other], [other, name]].find { |a, _| tracks[a]&.clip } || [name, other]
          clip = tracks[from]&.clip
          text = clip && (clip.to_ruby rescue nil)
          text = nil if text && text.length > 80
          given = text ? "bg #{to.inspect}, #{text}" : "bg #{to.inspect}, clip (the clip #{from.inspect} plays; ruby #{from.inspect} prints it)"
          "wire #{name.inspect}, #{other.inspect}: wire plays a MIDI stream into a track, and #{other.inspect} is a track; " \
            "to layer #{to.inspect} on #{from.inspect}'s notes, give it the same clip: #{given} " \
            "(wire #{to.inspect}, clip.stream plays a clip as a stream; a MIDI input by name is arm #{name.inspect}, input: \"name\")"
        end

        # The wired tracks: a Hash from track name to its stream's text
        # (Ruby for streams that print, `live ...` for live ones).
        def wires
          arms.select { |_, a| a.wired? }.transform_values { |a| a.wire.text }
        end

        # The wired tracks' Wires (a Hash from track name to Wire), for
        # set documents (GraphIO::SetWriter).
        def wire_definitions
          arms.select { |_, a| a.wired? }.transform_values(&:wire)
        end
      end
    end
  end
end

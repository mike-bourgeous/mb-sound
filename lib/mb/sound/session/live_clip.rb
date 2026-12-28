module MB
  module Sound
    class Session
      class MidiInput
        # Live MIDI input dressed as a clip, so a track's patch (a block
        # that builds a graph from a clip) can play what is played on the
        # keyboard: armed tracks monitor their input through it (see
        # Arrangement#arm).  It has the clip output methods (#notes, #tone,
        # #amp_env, #synth, ...), each on a new tap of the input (see
        # MidiInput#stream), and #transpose; other clip methods raise
        # (an instrument plays the notes it is given: feel that moves notes
        # in time, such as humanize or swing, belongs with what makes the
        # notes; ux-friction-5).  Unlike a
        # Clip's, its Notes apply the sustain pedals.
        class LiveClip
          # The Session::MidiInput played.
          attr_reader :input

          def initialize(input, transforms = [])
            @input = input
            @transforms = transforms.freeze
          end

          # A new MIDI::Stream of the input (with any #transpose applied).
          def stream
            @transforms.reduce(@input.stream) { |s, (m, args, kwargs)| s.public_send(m, *args, **kwargs) }
          end

          # A new #stream, for MIDI::Stream.for (so anything that plays a
          # MIDI source, such as a drum kit, plays live input too).
          def to_midi_stream
            stream
          end

          # A MB::Sound::Notes on a new #stream (see Sequence::Clip#notes).
          def notes(transport: nil)
            MB::Sound::Notes.new(stream, sustain: true)
          end

          # The input transposed (see MIDI::Stream#transpose).
          def transpose(step, scale: nil, root: nil)
            self.class.new(@input, @transforms + [[:transpose, [step], { scale: scale, root: root }]])
          end

          %i[trigger gate number hz freq].each do |m|
            define_method(m) { |transport: nil| notes.public_send(m) }
          end
          alias tone hz
          alias pitch hz
          alias frequency freq

          # See Sequence::Clip#velocity.
          def velocity(range: 0.0..1.0, transport: nil)
            v = notes.velocity
            range == (0.0..1.0) ? v : v * (range.end - range.begin) + range.begin
          end

          # See Sequence::Clip#period.
          def period(transport: nil)
            1 / freq
          end

          %i[env amp_env fm_env filter_env].each do |m|
            define_method(m) { |attack = nil, decay = nil, sustain = nil, release = nil, gm: false, transport: nil, **options|
              notes.public_send(m, attack, decay, sustain, release, gm: gm, **options)
            }
          end

          # Says that it's #env (see EnvelopeMethods#envelope).
          def envelope(*, **) = EnvelopeMethods.not_env('clip.')

          alias amp_envelope amp_env
          alias fm_envelope fm_env
          alias filt_env filter_env
          alias filter_envelope filter_env

          # A polyphonic Synth playing the input (see Sequence::Clip#synth),
          # with 8 voices by default, as MIDI::Stream#synth (fixes-24, the
          # maintainer, 2026-12-06: "8, like streams"; it was 2, so a chord
          # played on an armed track stole its own notes).
          def synth(voices: 8, **options, &block)
            raise ArgumentError, 'Pass a block that builds a graph for one voice' unless block
            s = MB::Sound::Synth.new(stream, voices: voices, **options, &block)
            s.outputs.length > 1 ? GraphNode::Channels.new(s.outputs) : s
          end

          # A sampler synth playing the input on +instrument+ (an
          # Instrument, Sample, or Slices), as Clip#sampler, with the voices
          # the patch gives (one by default, as on the clip it plays in
          # scenes).  sf2-friction-1: N109's :vox, :answer, and :smear
          # patches call `c.sampler(sample)`, so arming them printed "can't
          # monitor live MIDI (... sampler isn't a graph method of a
          # Session::MidiInput::LiveClip)".
          def sampler(instrument, voices: 1, **options, &block)
            MB::Sound.sampler(self, instrument, voices: voices, **options, &block)
          end

          def looping?
            true
          end

          def named?
            false
          end

          def name
            nil
          end

          def to_s
            "live #{@input}"
          end

          # Short (the input's inspect would show the whole Session).
          def inspect
            "#<LiveClip #{self}>"
          end

          def method_missing(name, *args, **kwargs, &block)
            if Sequence::Clip.method_defined?(name)
              raise NoMethodError, "#{name} isn't available on live MIDI input (a track's patch monitoring an armed track gets live input in place of a clip)"
            end
            super
          end

          def respond_to_missing?(name, include_private = false)
            super
          end
        end
      end
    end
  end
end

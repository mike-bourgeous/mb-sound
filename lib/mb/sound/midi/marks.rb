module MB
  module Sound
    module MIDI
      # True if +source+ may play notes carrying the note mark +mark+
      # (:flam, :pitch, or :reverse; Sequence::Event's and MIDI::Event's
      # fields): a clip or grid with such an event, a generator clip whose
      # generator says it makes them (Clip.generate's +marks:+), or a
      # Notes, Stream, or transform reading one.  Live input and MIDI files
      # have none, so instruments built for them skip the nodes that read
      # marks.  Drum kits and samplers build per-note pitch, reverse, and
      # flams only for sources that may carry them (Drums.flams?,
      # Sampler::Instrument#play's +reverse+), so nothing changes for the
      # others.
      def self.marked?(source, mark)
        case source
        when Sequence::Kit
          source.rows.each_value.any? { |c| marked?(c, mark) }
        when Sequence::Clip
          source.events.any? { |e| !e[mark].nil? } ||
            source.variations.any? { |v| v.block.respond_to?(:marks) && v.block.marks&.include?(mark) }
        when MIDI::ClipSource
          marked?(source.clip, mark)
        when MB::Sound::Notes
          marked?(source.stream, mark)
        when MIDI::Stream
          marked?(source.source, mark)
        when MIDI::Transform
          marked?(source.parent, mark)
        when Array
          source.any? { |s| marked?(s, mark) }
        else
          false
        end
      end
    end
  end
end

module MB
  module Sound
    module UI
      # The `channel:` placement option of the MIDI panes (:midi, :midi_ccs,
      # :midi_notes, :midi_cc_history; midi-charts-2, 2026-12-12, the
      # maintainer's "Channel option sounds good"): `ui.show :midi_ccs,
      # channel: 10` or `pane :midi, channel: 10` in a layout shows one MIDI
      # channel, counted from 1 (MIDI::Channel.of), and `ui.save` keeps it
      # with the layout.  Without it a pane shows the channel it was made
      # with (+channel:+ to its constructor, as bin/midi's chart scripts
      # make theirs), else every channel.  Tiles hand a placement's options
      # to its pane in its state Hash (state[:opts]).
      module MidiChannelOption
        # What the option means (help, did-you-mean).
        CHANNEL_OPTION = 'one MIDI channel, 1 to 16 (nil or none: every channel)'

        # The channel this pane was made for (1..16), or nil for all.
        attr_reader :channel

        def placement_options = super.merge(channel: CHANNEL_OPTION)

        def placement_value!(key, value)
          return super unless key == :channel
          MIDI::Chart.channel!(value)
        end

        # The channel this placement shows (1..16, or nil for all): its
        # `channel:` option, else the pane's own.  Raises ArgumentError for
        # a bad option (a hand-edited saved layout); see #channel_problem.
        def shown_channel(state)
          opts = state[:opts]
          return @channel unless opts&.key?(:channel)
          MIDI::Chart.channel!(opts[:channel])
        end

        # Writes why the placement's `channel:` option is wrong and returns
        # true, or returns false when it is fine.
        def channel_problem?(c, state)
          shown_channel(state)
          false
        rescue ArgumentError => e
          c.text_fit(0, 0, "channel: #{e.message}", c.w, :bad)
          true
        end

        # "ch10", or "all channels".
        def self.text(channel) = channel ? "ch#{channel}" : 'all channels'
      end
    end
  end
end

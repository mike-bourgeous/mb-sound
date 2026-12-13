module MB
  module Sound
    module MIDI
      # Names of the parameters MIDI::ParamDecoder decodes (midi-params-1,
      # 2026-12-12), for people reading what came in (the controller
      # history, the MIDI pane, bin/midi's plain lines): the registered
      # parameters (RPNs) by their standard names, a 14-bit controller
      # pair by its controller's (MIDI::ControlNames), and NRPNs by number
      # only (each manufacturer's own).  Kept apart from ControlNames,
      # which names the controllers themselves.
      #
      #     MB::Sound::MIDI::ParamNames.label(:rpn, 0)     # => "rpn 0 (0:0) Bend Range"
      #     MB::Sound::MIDI::ParamNames.label(:nrpn, 151)  # => "nrpn 151 (1:23)"
      #     MB::Sound::MIDI::ParamNames.label(:cc14, 1)    # => "cc 1+33 Mod Wheel"
      module ParamNames
        # Registered parameters (RPN number as MSB * 128 + LSB => [short,
        # full]): MIDI 1.0's pitch bend sensitivity, fine and coarse
        # tuning, the MIDI Tuning Standard's tuning program and bank,
        # CA-026's modulation depth range, and the null function (127,
        # 127).
        RPNS = {
          0 => ['Bend Range', 'Pitch Bend Sensitivity (semitones, cents)'],
          1 => ['Fine Tune', 'Channel Fine Tuning'],
          2 => ['Coarse Tune', 'Channel Coarse Tuning (semitones)'],
          3 => ['Tuning Program', 'Tuning Program Change'],
          4 => ['Tuning Bank', 'Tuning Bank Select'],
          5 => ['Mod Depth Range', 'Modulation Depth Range'],
          16_383 => ['Null', 'Null Function (no parameter)'],
        }.transform_values { |pair| pair.map(&:freeze).freeze }.freeze

        module_function

        # A parameter's short name: an RPN's standard name, a 14-bit pair's
        # controller name, the null NRPN's; nil for other NRPNs.  +kind+
        # is :rpn, :nrpn, or :cc14 (MIDI::ParamNumber).
        def short(kind, number)
          case kind
          when :rpn then RPNS[number]&.first
          when :nrpn then number == 16_383 ? RPNS[number].first : nil
          when :cc14 then ControlNames.short(number)
          end
        end

        # A parameter's full name (see #short), or nil.
        def full(kind, number)
          case kind
          when :rpn then RPNS[number]&.last
          when :nrpn then number == 16_383 ? RPNS[number].last : nil
          when :cc14 then ControlNames.full(number) && "#{ControlNames.full(number)} (14-bit, with #{number + 32})"
          end
        end

        # The number as people read it: an NRPN's or RPN's 14-bit number,
        # then its MSB:LSB halves ("nrpn 151 (1:23)", "rpn 0 (0:0)"; the
        # maintainer, 2026-12-12: "The BCF's UI shows NRPN numbers as 14-bit
        # values, so it's worth considering doing the same by default"), or
        # a 14-bit pair's controllers ("cc 1+33").
        def number_text(kind, number)
          kind == :cc14 ? "cc #{number}+#{number + 32}" : "#{kind} #{number} #{halves(kind, number)}"
        end

        # An NRPN's or RPN's halves, "(1:23)" (MSB:LSB), or nil for a pair.
        def halves(kind, number)
          kind == :cc14 ? nil : "(#{number >> 7}:#{number & 127})"
        end

        # "rpn 0 (0:0) Bend Range", "nrpn 151 (1:23)", "cc 1+33 Mod Wheel".
        def label(kind, number)
          name = short(kind, number)
          name ? "#{number_text(kind, number)} #{name}" : number_text(kind, number)
        end
      end
    end
  end
end

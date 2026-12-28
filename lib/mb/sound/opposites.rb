module MB
  module Sound
    # Console commands and their opposite actions (desktop-notes-5, the
    # maintainer's note after `unarm :piano` failed: "Alias unarm to
    # disarm; generally want un- to be the opposite action unless it
    # makes extreme grammatical nonsense").  One table: the guard spec
    # (spec/lib/mb/sound/help/opposites_spec.rb) checks that every pair
    # exists as console commands listed in help, that every un- or dis-
    # command is in it, and that each verb left out has its reason and a
    # did-you-mean naming the working form (ErrorFormat's word guesses).
    module Opposites
      # Command => its un- opposite (a console command or alias).  Where
      # the opposite was spelled otherwise first (disarm), the un- form is
      # an alias and the original stays the canonical name printed and
      # saved.
      # What stops a recording of the master bus (rec_audio's opposite).
      STOP_REC_AUDIO = 'stop_rec_audio (stops recording the master bus; rec_audio started it, and stop stops players)'

      PAIRS = {
        arm: :unarm, # (alias of disarm)
        mute: :unmute,
        solo: :unsolo,
        hold: :unhold,
        cue: :uncue,
        track: :untrack,
        play: :unplay, # (each of untrack, unplay, and unbus takes out whatever has the name)
        wire: :unwire,
        feed: :unfeed, # (takes the send out)
        bus: :unbus,
        loop!: :unloop!, # (alias of onward)
        lock: :unlock, # (lock :off)
        pause: :unpause, # (plays on, as start does after a pause)
        learn: :unlearn, # (forgets the knob's controller)
        assign: :unassign, # (removes the set's controller binding; live knobs M2)
      }.freeze

      # Opposite commands that aren't un- forms (ux-friction-9: the
      # maintainer's `fadeout :bass`, then `fadein :bass`, which wasn't a
      # command): command => its opposite, both console commands listed in
      # help (the guard spec checks them as it checks PAIRS).
      CANCEL = 'cancel 2 (a scheduled block, by its number: scheduled lists them), cancel (every one of them), or undo (the one just typed)'

      WORD_PAIRS = {
        fadeout: :fadein,
        stop: :resume,
        # (ux-friction-10: `stop` while recording stopped a player)
        rec_audio: :stop_rec_audio,
      }.freeze

      # Commands whose un- form is not a command, with why, and what an
      # `un<command>` typed anyway suggests (ErrorFormat): name => [reason,
      # suggestion Proc of the first argument].
      LEFT_OUT = {
        bind: ['bind is one undo step, so undo takes it back',
               ->(*) { 'undo (bind is one undo step; ui.unbind is for keys in the tiles)' }],
        connect: ['connect is wire under another name, so its opposite is unwire ("unconnect" is not a word)',
                  ->(name = nil, *) { "unwire#{" #{name.inspect}" if name.is_a?(Symbol)} (connect is wire)" }],
        suspend: ['a toggle: suspend again plays on (unpause too)',
                  ->(*) { 'suspend again, or unpause (suspend toggles)' }],
        # (ux-friction-10: the maintainer's `stop` while recording, then
        # `stop the aduio`, before stop_rec_audio; audio commands all say
        # audio, omnibus6)
        rec_audio: ['its opposite is stop_rec_audio (audio commands all say audio)',
                    ->(*) { STOP_REC_AUDIO }],
        rec: ['a MIDI rec ends by itself after its length, and undo takes one back before it lands',
              ->(*) { 'undo (a MIDI rec that has not landed; one that has ends by itself after its length), or stop_rec_audio (a recording of the master bus)' }],
        # (his take of 2026-12-27: `every(1.beat) { ... }`, then `unschedule`
        # and `unevery`)
        **%i[every at_bar after].to_h { |w| [w, ['cancel takes blocks back, and undo the one typed last', ->(*) { CANCEL }]] },
      }.freeze

      # Words that start with un- or dis- and are no opposite of a
      # command (Ruby's own methods are left out by the guard).
      NOT_OPPOSITES = %i[undo undo_change unwrap_phase distance distance_sounds].freeze

      # Opposite words people try that aren't un- forms, and what they
      # meant (ErrorFormat's word guesses): name => Proc of the first
      # argument.
      OTHER_WORDS = {
        disconnect: LEFT_OUT[:connect][1],
        unconnect: LEFT_OUT[:connect][1],
        unschedule: LEFT_OUT[:every][1],
        **%i[stop_rec stop_recording stop_audio stop_record end_rec end_recording rec_stop rec_off].to_h { |w| [w, LEFT_OUT[:rec_audio][1]] },
      }.freeze

      module_function

      # The word guesses for ErrorFormat: `un<command>` for each LEFT_OUT
      # command, and OTHER_WORDS.
      def word_guesses
        LEFT_OUT.to_h { |name, (_, hint)| [:"un#{name}", hint] }.merge(OTHER_WORDS)
      end
    end
  end
end

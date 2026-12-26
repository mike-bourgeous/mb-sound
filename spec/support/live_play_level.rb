# The level a `play` in a non-realtime Session (the help and guide guards) has
# in the console: a render puts it in the mix, where the master gain turns a
# recording down too, but a live one plays as it is (Session::Aside, :level).
module LivePlayLevel
  # Makes MB::Sound.play in this example give recordings the master gain back.
  def play_at_live_level
    allow(MB::Sound).to receive(:play).and_wrap_original do |play, *sound, **options|
      if sound.length == 1 && MB::Sound::PlaybackMethods.recording?(sound[0])
        options[:gain] = (options[:gain] || 1).to_f / MB::Sound::Session.current.master_gain
      end
      play.call(*sound, **options)
    end
  end
end

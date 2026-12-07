require_relative '../opposites'

module MB
  module Sound
    module Help
      # The un- words' table lives in MB::Sound::Opposites, loaded with
      # ErrorFormat (help itself loads only on first use); this name keeps
      # it under help for the guard spec and the notes that name it.
      Opposites = MB::Sound::Opposites
    end
  end
end

# Every sound of the library packs on a track (library_packs_spec.rb plays
# one in sixteen in the everyday tier).
require_relative '../../support/library_pack_sounds'

RSpec.describe('the library packs, every sound', :slow, :aggregate_failures) do
  after { MB::Sound.rewind }

  LibraryPackSounds.names.each { |name| include_examples 'a pack sound on a track', name }
end

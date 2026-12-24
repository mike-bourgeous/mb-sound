# Every sound of the library packs on a track and past the end of a clip
# (library_packs_spec.rb plays a few in the everyday tier).
require_relative '../../support/library_pack_sounds'

RSpec.describe('the library packs, every sound', :slow, :aggregate_failures) do
  after { MB::Sound.rewind }

  LibraryPackSounds.names.each do |name|
    include_examples 'a pack sound on a track', name
    include_examples 'a pack sound after its clip', name
  end
end

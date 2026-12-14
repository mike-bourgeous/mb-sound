require_relative '../../../../support/surface_first_touch'

# The slow tier of the surface's first-touch sweep (surface-hands-on-2; the
# kits and the first eight instruments run every time in
# session_side_spec.rb): every other shipped instrument, each DESIGN page
# gathered and refreshed with rings, its first unbound param bound by a
# first touch, with no error and the bound knob mapping the control as the
# unbound display did.
RSpec.describe('Surface first touches on every shipped instrument', :slow) do
  include SurfaceFirstTouch

  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  MB::Sound::Library.index.entries(kind: :instrument).drop(8).each_slice(12).with_index do |group, i|
    it "binds first touches on instruments #{9 + i * 12}..#{8 + i * 12 + group.length}, with no error and the same mapping" do
      expect(group.to_h { |e| [e.head_path, first_touches(e)] }.reject { |_, v| v.empty? }).to eq({})
    end
  end
end

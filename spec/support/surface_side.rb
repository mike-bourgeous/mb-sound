# A stand-in for Surface::SessionSide in the mapper specs: records what the
# mapper asks of the session (spec/lib/mb/sound/surface/*mapper_spec.rb).
module MapperSpec
  # Records what the mapper asks of the session.
  class Side
    attr_reader :calls, :positions
    attr_accessor :diffs, :refuse, :level, :playing, :params, :changed

    def initialize(params = 10)
      @params = params
      @calls = []
      @positions = Hash.new(0.5)
      @diffs = {}
      @level = 0.8
      @refuse = nil
      @ring_kinds = {}
      @changed = false
      @playing = nil # (nil: the stand-in doesn't say; true/false: #playing? and #playing_now?)
    end

    def playing?(_t) = @playing.nil? ? true : @playing
    def playing_now?(_t) = @playing.nil? ? true : @playing

    def inspected_track = nil
    def binding(i) = MB::Sound::Surface::SessionSide::Binding.new(knob: :"bass/p#{i}", label: "p#{i}", param: :"p#{i}")
    def sections(_t) = { source: [binding(1)], filter: (1..@params).map { |i| binding(i) } }

    # (a graph change, a bind's rebuild: the mapper gathers its pages again)
    def sections_changed?(_t) = (c = @changed; @changed = false; c)
    def position(k) = k == :phones ? nil : @positions[k]

    # Ring kinds by knob (else what the knob's last name part says).
    attr_reader :ring_kinds

    def ring_kind(k, filter: nil)
      ring_kinds.fetch(k) { MB::Sound::Surface::RingStyle.kind(MB::Sound::Session::Name[k].leaf.to_s, filter: filter) }
    end
    def preview(k, v) = (@calls << [:preview, k, v.round(3)]; @positions[k] = v)
    def commit(k) = (@calls << [:commit, k]; "turn #{k.inspect}")
    def level_position = @level

    def level_position=(v)
      @calls << [:level, v.round(3)]
      @level = v
    end

    def diff(_t) = @diffs
    def revert(t, *p) = @calls << [:revert, t, *p]
    def step(t, by) = (@calls << [:step, t, by]; Data.define(:name).new(name: :next_one))
    def audition(t) = (@calls << [:audition, t]; "auditioning #{t}")
    def saved_values(_t) = { :"bass/p1" => 0.1 }
    def values(names) = names.to_h { |n| [n, @positions[n]] }
    def restore(v) = v.each { |k, x| @calls << [:restore, k, x]; @positions[k] = x }

    def save(t, replace: false)
      raise ArgumentError, @refuse if @refuse

      @calls << [:save, t, replace]
      "/user/#{t}_v2.rb"
    end
  end
end

module TracksMapperSpec
  class Side < MapperSpec::Side
    attr_accessor :tracks, :scenes, :muted, :soloed, :cued, :state, :heard, :bpm_now
    attr_reader :lines

    def initialize
      super
      @tracks = %i[drums bass keys pad lead fx vox perc]
      @scenes = %i[intro verse chorus]
      @muted = []
      @soloed = []
      @cued = []
      @state = :stopped
      @heard = {}
      @lines = []
      @bpm_now = 120.0
    end

    def track_names = @tracks
    def scene_names = @scenes
    def level_knob(t) = :"#{t}/level"
    def pan_knob(t) = :"#{t}/pan"
    def key_knob(t) = :"#{t}/key"
    def send_knob(t, i) = i.zero? ? :"#{t}>verb" : nil
    def macro_knob(t, i) = :"#{t}/m#{i}"
    def heard_position(t) = @heard.fetch(t, 0.5)
    def muted?(t) = @muted.include?(t)
    def soloed?(t) = @soloed.include?(t)
    def cued?(t) = @cued.include?(t)
    def transport_state = @state
    def bpm = @bpm_now
    def master_gain_position = 0.8
    def master_gain_position=(v)
      @calls << [:master_gain, v.round(3)]
    end

    def run(code) = (@lines << code)
  end
end

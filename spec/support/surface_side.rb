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

    # (its sections eight a page, as they come)
    def pages(t)
      sections(t).to_h { |sec, list|
        [sec, list.each_slice(8).with_index.map { |x, i|
          MB::Sound::Surface::SessionSide::Columns.new(title: "#{sec.to_s.upcase}#{" #{i + 1}" if i > 0}", seat: nil, voice: nil, nth: i, bindings: x + [nil] * (8 - x.length))
        }]
      }
    end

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

    # (edits by knob: { :"bass/p2" => [definition, now] }, as a track's
    # container has them; SessionSide#diff)
    def diff(_t) = @diffs
    def step(t, by) = (@calls << [:step, t, by]; Data.define(:name).new(name: :next_one))
    def audition(t) = (@calls << [:audition, t]; "auditioning #{t}")

    # The console lines DESIGN's COMPARE, REVERT, and WRITE run on the
    # track's container (live knobs M1b), answered as Session#compare_sound
    # and friends answer: COMPARE puts each edited knob at its definition
    # and back.
    def run(code)
      @calls << [:run, code]
      case code
      when /\Acompare (\S+)/
        name = Regexp.last_match(1)
        if @compared
          @compared.each { |k, v| @positions[k] = v }
          @compared = nil
          "compare #{name}: back to your edits"
        elsif @diffs.empty?
          "compare #{name}: nothing to compare (it plays as defined)"
        else
          @compared = @diffs.keys.to_h { |k| [k, @positions[k]] }
          @diffs.each { |k, (d, _)| @positions[k] = d }
          "compare #{name}: #{@diffs.length} edits at the definition (compare #{name} again returns)"
        end
      when /\Arevert (\S+)/
        name = Regexp.last_match(1)
        hit = @diffs.keys.select { |k| k.inspect == name || k.to_s.start_with?("#{name.delete_prefix(':')}/") }
        hit.empty? ? "revert #{name}: nothing to revert (it plays as defined)" : "revert: #{hit.length} back to the definition"
      when /\Aupdate! (\S+)/
        name = Regexp.last_match(1)
        @diffs.empty? ? "update! #{name}: nothing new (it plays as defined)" : "update! #{name}: #{@diffs.length} parameters written into the definition"
      end
    end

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
    attr_writer :preview_at
    def preview_gain_position = @preview_at || 0.75
    def preview_gain_position=(v)
      @calls << [:preview_gain, v.round(3)]
      @preview_at = v
    end

    def master_gain_position = 0.8
    def master_gain_position=(v)
      @calls << [:master_gain, v.round(3)]
    end

    def run(code) = (@lines << code; super(code) || @lines)
  end
end

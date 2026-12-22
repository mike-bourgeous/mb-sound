require 'yaml'
require_relative '../../../../support/setting_states'

# The names of the numbers inside a sound are part of a saved set (live knobs
# M5, format 38: `with(...)`, `turn` lines, takes): a name that goes is a
# setting lost from every set that turned it.  Names here are those of the
# state guard's examples and a few library sounds; new ones are free, and one
# that must go needs a format step (Session::Container::OldNames did it for
# 37's).
RSpec.describe('format 38: the names of the numbers inside a sound stay', :aggregate_failures) do
  FORMAT38_NAMES = File.expand_path('../../../../fixtures/graph_io/format38/names.yml', __dir__)
  FORMAT38_SOUNDS = %i[init acid bar house_bass jungle_keys dnb_reese fm_ep ambient_bowl funk_choir scan_pad trap_808 trailer tr808 tr909].freeze

  after { MB::Sound.rewind }

  # { what => its paths }
  def self.names(part)
    if part == :sounds
      FORMAT38_SOUNDS.to_h { |n|
        e = MB::Sound::Library.index.entries.find { |x| x.name == n && %i[instrument kit].include?(x.kind) && x.shelf.shipped? }
        clip = e.kind == :kit ? MB::Sound.grid(16, kick: 'x...x...', snare: '....x...', closed_hat: 'x.x.x.x.').loop : MB::Sound.seq(MB::Sound::A2, MB::Sound::C3).n8.loop
        [n.to_s, paths { MB::Sound.track(:x, clip, e) }]
      }
    else
      seen = Hash.new(0)
      SettingStates.families.fetch(part).to_h { |e|
        what = "#{e.holder} #{e.key}"
        list = paths { MB::Sound.track(:x, SettingStates::RIFF.call, &SettingStates.code(e)) }
        # (each example plays in one plain synth: its names once, below)
        list = list.grep_v(%r{\A(amp_env|synth)/}) unless seen.empty?
        [(seen[what] += 1) > 1 ? "#{what} #{seen[what]}" : what, list]
      }
    end
  end

  def self.paths(&track)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2)
    MB::Sound::Session.with_context(session: s, &track)
    s.container?(:x).entries.select { |_, e| e.knob }.keys.map(&:to_s).sort
  ensure
    s&.close
  end

  [:sounds, *SettingStates.families.keys].each do |part|
    it "#{part}: every name format 38 had" do
      now = self.class.names(part)
      if ENV['UPDATE_NAMES'] == '1' # (before format 38 is released, or for new sounds)
        all = File.exist?(FORMAT38_NAMES) ? YAML.load_file(FORMAT38_NAMES) : {}
        FileUtils.mkdir_p(File.dirname(FORMAT38_NAMES))
        File.write(FORMAT38_NAMES, YAML.dump(all.merge(part.to_s => now.transform_values { |v| v.join(' ') }).sort.to_h, line_width: 200))
      end
      YAML.load_file(FORMAT38_NAMES).fetch(part.to_s).each do |what, names|
        gone = names.split - now.fetch(what, [])
        expect(gone).to eq([]), "#{what}: sets saved with #{gone.first(6).join(', ')}#{" and #{gone.length - 6} more" if gone.length > 6} would lose them (UPDATE_NAMES=1 only with a format step)"
      end
    end
  end
end

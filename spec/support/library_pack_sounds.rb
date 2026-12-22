require File.expand_path('../../bin/save_presets.rb', __dir__)

# The library packs' sounds (bin/save_presets.rb's LIBRARY_PATCH_TABLES
# after the song voices), and what each keeps on a track.
module LibraryPackSounds
  module_function

  def all = MB::Sound::LIBRARY_PATCH_TABLES.drop(2).flat_map { |table, *| table.to_a }.to_h

  def names = all.keys

  # Seconds until +name+ has spoken: pads and risers take their time.
  def seconds(name)
    (all.fetch(name)[:tags] & %i[slow evolving build]).empty? ? 0.5 : 2.0
  end

    # The console code in the block played in a Session for +seconds+: the
    # left channel.
    def play(seconds, &block)
      MB::Sound.rewind
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      session = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
      MB::Sound::Session.with_context(session: session) { MB::Sound.with_seed(0) { MB::Sound.instance_exec(&block) } }
      (seconds * 60).round.times { session.process_buffer }
      Numo::DFloat.cast(out.captured[0])
    ensure
      session&.close
    end
end

# :clean_808's cutoff of 0 meant "no filter" as a number and a 0 Hz filter
# as a track's knob, 44 dB down, and its legato strikes never came in a
# loop that starts with a rest.
RSpec.shared_examples('a pack sound on a track') do |name|
  it "plays #{name} on a track as in code, and in a loop that starts with a rest" do
    note = MB::Sound::C3
    seconds = LibraryPackSounds.seconds(name)
    code = LibraryPackSounds.play(seconds) { bg :t, MB::Sound::L.inst.public_send(name).(seq(note.n1.stretch(2)).loop) }
    tracked = LibraryPackSounds.play(seconds) { track :t, seq(note.n1.stretch(2)).loop, name; bg :t }
    expect(rms_db(code)).to be > -50
    expect(rms_db(tracked - code)).to be < rms_db(code) - 80

    # (a beat's rest, then the note: the second half is the note's)
    late = LibraryPackSounds.play(0.5 + seconds) { track :t, seq(MB::Sound::R.n4, note.n1.stretch(2)).loop, name; bg :t }
    expect(rms_db(late[24_000..])).to be > rms_db(tracked) - 6
  end
end

# Three notes that end: a strike whose banks stopped reading a shared note
# at different times stopped its player seconds after the clip.
RSpec.shared_examples('a pack sound after its clip') do |name|
  it "plays #{name} on past the end of a clip without an error" do
    clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8
    MB::Sound.bpm(120)
    node = MB::Sound.with_seed(0) { MB::Sound.preset(name, midi: clip) }
    outs = node.is_a?(MB::Sound::GraphNode) ? [node] : node.to_a
    expect { 300.times { break if outs.map { |o| o.sample(800) }.any?(&:nil?) } }.not_to raise_error
  end
end

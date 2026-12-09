require 'mb/sound/help'

# The console's opposite actions (desktop-notes-5, the maintainer: "Alias
# unarm to disarm; generally want un- to be the opposite action unless it
# makes extreme grammatical nonsense"): Help::Opposites is the one table,
# and this guard keeps the console and the table in step.
RSpec.describe(MB::Sound::Help::Opposites, :aggregate_failures) do
  let(:console) { MB::Sound.singleton_class.public_instance_methods(true) - Module.public_instance_methods(true) - Object.public_instance_methods(true) }
  let(:listed) { MB::Sound::Help::TOPICS.values.flat_map(&:names) }

  it 'has both sides of every pair as console commands listed in a help topic' do
    described_class::PAIRS.each do |verb, opposite|
      expect(console).to include(verb), "#{verb} is no console command"
      expect(console).to include(opposite), "#{opposite} (the opposite of #{verb}) is no console command"
      expect(listed).to include(opposite), "#{opposite} isn't listed in a help topic's commands"
    end
  end

  # (ux-friction-9: `fadein` after `fadeout` wasn't a command)
  it 'has both sides of every word pair as console commands listed in a help topic' do
    expect(described_class::WORD_PAIRS).to include(fadeout: :fadein)
    described_class::WORD_PAIRS.each do |verb, opposite|
      [verb, opposite].each do |m|
        expect(console).to include(m), "#{m} is no console command"
        expect(listed).to include(m), "#{m} isn't listed in a help topic's commands"
      end
    end
  end

  it 'lists every un- and dis- console command as an opposite' do
    opposites = described_class::PAIRS.values
    words = console.select { |m| m.to_s.match?(/\A(un|dis)[a-z]/) } - described_class::NOT_OPPOSITES
    words.each do |m|
      original = MB::Sound.method(m).original_name
      known = opposites.include?(m) || opposites.any? { |o| MB::Sound.method(o).original_name == original }
      expect(known).to eq(true), "#{m} is an un- or dis- command missing from Help::Opposites::PAIRS (or NOT_OPPOSITES if it is no opposite)"
    end
  end

  it 'leaves verbs out only with a reason, and points their un- word at what works' do
    described_class::LEFT_OUT.each do |verb, (reason, _)|
      expect(console).to include(verb)
      expect(reason).to match(/\w{4}/)
      word = :"un#{verb}"
      expect(console).not_to include(word), "#{word} exists: move #{verb} to PAIRS"
      e = (MB::Sound.module_eval("#{word} :x") rescue $!)
      expect(MB::Sound::ErrorFormat.summary(e)).to match(/did you mean /), "#{word} has no did-you-mean"
    end
  end

  it 'plays the new opposites as their canonical commands' do
    expect(MB::Sound.method(:unarm).original_name).to eq(:disarm)
    expect(MB::Sound.method(:unarm_track).original_name).to eq(:disarm)
    expect(MB::Sound.unlock.name).to eq(:off)
    MB::Sound.lock(:play)
    expect(MB::Sound.lock).not_to be_nil
    expect(MB::Sound.unlock.name).to eq(:off)
    expect(MB::Sound.lock).to be_nil
    expect(MB::Sound.unpause.detail).to match(/not paused/)
  ensure
    MB::Sound.lock(:off)
  end
end

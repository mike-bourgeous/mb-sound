# Where the MIDI bridge's hub runs in a container, and the command that
# makes its checkout (bin/midi/midi_bridge.rb --container, --hub-checkout).
RSpec.describe(MB::Sound::MIDI::Bridge::Container) do
  it 'runs the hub from the container-local checkout when the container has it, else from /mb-sound, saying which' do
    out = StringIO.new
    asked = []
    yes = ->(*cmd) { asked << cmd; true }
    expect(described_class.workdir('podman', 'mb-sound', nil, out: out, runner: yes)).to eq('/claude/worktrees/bridge-hub')
    expect(asked).to eq([%w[podman exec mb-sound test -x /claude/worktrees/bridge-hub/bin/midi/midi_bridge.rb]])
    expect(out.string).to eq("midi_bridge.rb: the hub runs from /claude/worktrees/bridge-hub in mb-sound (its own checkout and builds)\n")

    out = StringIO.new
    expect(described_class.workdir('docker', 'mb-sound', nil, out: out, runner: ->(*) { false })).to eq('/mb-sound')
    expect(out.string).to include("from /mb-sound in mb-sound: it starts slowly over the shared tree and uses /mb-sound's builds", '--hub-checkout')
    expect(described_class.workdir('docker', 'x', '/work', out: StringIO.new, runner: ->(*) { raise 'not asked' })).to eq('/work')
  end

  it 'makes a locked detached worktree at master-ai or checks out master-ai in it, then compiles there, never in /mb-sound' do
    path = File.dirname(tmp_path('hub/x'))
    fresh = File.join(path, 'new')
    expect(described_class.checkout_steps(fresh, repo: '/repo')).to eq([
      ['git', '-C', '/repo', 'worktree', 'add', '--lock', '--reason', 'bridge hub checkout', '--detach', fresh, 'master-ai'],
      %w[bundle install --quiet], %w[bundle exec rake -f Rakefile compile]
    ])
    FileUtils.mkdir_p(path)
    File.write(File.join(path, '.git'), "gitdir: /repo/.git/worktrees/hub\n")
    expect(described_class.checkout_steps(path, repo: '/repo').first).to eq(['git', '-C', path, 'checkout', '--quiet', '--detach', 'master-ai'])
    %w[/mb-sound /app].each do |path| # (/app is a link to it)
      expect { described_class.checkout_steps(path, repo: '/mb-sound') }.to raise_error(ArgumentError, /\/mb-sound is the shared checkout/)
    end

    ran = []
    out = StringIO.new
    status = described_class.checkout(path, repo: '/repo', out: out, runner: ->(*cmd, chdir:) { ran << [cmd.first(2), chdir]; cmd[1] != 'install' })
    expect(status).to eq(1)
    expect(ran).to eq([[['git', '-C'], path], [%w[bundle install], path]])
    expect(out.string.lines.last).to eq("midi_bridge.rb --hub-checkout: bundle install --quiet\n")
  end
end

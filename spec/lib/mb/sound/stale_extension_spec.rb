# A C extension older than the Ruby loading it raises a clear load error
# naming the library and the command (before: `undefined method
# 'freq_shift' for class FastFilter` stopped the MIDI bridge's hub at load).
RSpec.describe(MB::Sound::StaleExtension) do
  it 'guards every extension module loaded' do
    mods = described_class.modules
    expect(mods).to include(MB::FastSound, MB::Sound::FastFilter, MB::Sound::FastMIDI, MB::Sound::FastPlan, MB::Sound::FastLoop, MB::Sound::FastSampler)
    expect(mods.map { |m| m.singleton_class.include?(described_class::Guard) }.uniq).to eq([true])
    expect(MB::Sound::FastFilter.method(:svf)).to be_a(Method) # (what is there resolves as before)
  end

  it 'turns a missing method into a StaleExtensionError naming the library, the newer sources, and the command' do
    root = File.dirname(tmp_path('tree/x'))
    lib = File.join(root, 'lib/mb/sound/fast_widget.so')
    src = File.join(root, 'ext/mb/sound/fast_widget/fast_widget.c')
    FileUtils.mkdir_p([File.dirname(lib), File.dirname(src)])
    File.write(lib, '')
    File.write(src, '')
    File.utime(Time.now - 60, Time.now - 60, lib)
    mod = Module.new
    stub_const('MB::Sound::FastWidget', mod)
    text = described_class.message(mod, :freq_shift, root: root, features: [lib])
    expect(text).to eq('MB::Sound::FastWidget has no freq_shift: its C extension (lib/mb/sound/fast_widget.so) is older than its sources ' \
                       "(ext/mb/sound/fast_widget/fast_widget.c changed since it was built): run `bundle exec rake compile` in #{root}")
    expect(described_class.message(mod, :freq_shift, root: root, features: [])).to include('rebuild it (`bundle exec rake compile` in the checkout, or reinstall the gem)')

    described_class.guard(mod)
    expect { mod.method(:freq_shift) }.to raise_error(MB::Sound::StaleExtensionError, /MB::Sound::FastWidget has no freq_shift: its C extension/)
    expect { MB::Sound::Kernels.register(:spec_stale_widget, c: mod.method(:freq_shift), ruby: ->(*) {}) }.to raise_error(MB::Sound::StaleExtensionError)
  end
end

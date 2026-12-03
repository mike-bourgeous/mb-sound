require_relative 'support/allocation_budget'

# The allocation measuring window of render_allocations_spec.rb and the UI
# budget specs (spec/support/allocation_budget.rb).
RSpec.describe(AllocationBudget) do
  it 'counts objects per buffer by allocating site' do
    MB::Sound::Kernels.mode = :c # (also under MB_SOUND_KERNELS=check)
    keep = []
    m = AllocationBudget.measure(buffers: 10) { 3.times { keep << Object.new } }
    expect(m.objects_per_buffer).to be >= 3
    site, count, _ = m.top(1).first
    expect(site).to eq("spec/allocation_budget_spec.rb:#{__LINE__ - 3} Object")
    expect(count).to eq(3)
  end

  # GC is off in the window: a path allocating per sample (the kernels'
  # Ruby mirrors) once grew render_allocations_spec to 27 GB
  it 'stops a window past its object ceiling' do
    MB::Sound::Kernels.mode = :c
    expect {
      AllocationBudget.measure(buffers: 100, max_objects: 1000) { 100.times { Object.new } }
    }.to raise_error(AllocationBudget::WindowTooBig, /allocated \d+ objects in 1[01] of 100 buffers .*over 1000/)
    expect(GC.enable).to eq(false) # (GC back on: enable returns whether it was disabled)
  end

  it 'measures only C kernels, skipping under check or ruby modes' do
    MB::Sound::Kernels.mode = :c # (also under MB_SOUND_KERNELS=check)
    expect(AllocationBudget.unmeasurable).to be_nil
    MB::Sound::Kernels.mode = :check
    expect(AllocationBudget.unmeasurable).to match(/with kernels check the Ruby mirrors/)
    expect(AllocationBudget).to receive(:skip_example).with(/kernels check/).and_raise(StandardError, 'skipped')
    ran = false
    expect { AllocationBudget.measure(buffers: 1) { ran = true } }.to raise_error(StandardError, 'skipped')
    expect(ran).to eq(false)

    MB::Sound::Kernels.mode = :c
    MB::Sound::Kernels.set(fast_ui: :ruby)
    expect(AllocationBudget.unmeasurable).to match(/with kernels fast_ui=ruby/)
  ensure
    MB::Sound::Kernels.reset!
  end
end

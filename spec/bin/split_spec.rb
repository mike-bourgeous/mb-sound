require 'open3'

# bin/split.rb (record-split-1): a file for each sound in a file.
RSpec.describe('bin/split.rb', :aggregate_failures) do
  def split(*args) = Open3.capture2e('bin/split.rb', *args)

  it 'writes the pieces beside the file at its own rate, and never over others' do
    path = tmp_path('two.wav')
    x = Numo::SFloat.zeros(44_100 * 3)
    x[22_050...33_075] = 0.5
    x[88_200...99_225] = -0.25
    MB::Sound.write(path, [x, x * 0.5], sample_rate: 44_100)

    text, status = split('--dry-run', path)
    expect(status).to be_success, text
    expect(text).to match(/two_01\.wav .*peak -6\.0 dB.*\n.*two_02\.wav .*peak -12\.0 dB/)
    expect(File.exist?(path.sub('.wav', '_01.wav'))).to eq(false)

    text, status = split(path)
    expect(status).to be_success, text
    [[1, 0.5], [2, -0.25]].each do |n, level|
      piece = path.sub('.wav', "_0#{n}.wav")
      expect(MB::Sound::FFMPEGInput.parse_info(piece)[:streams][0][:sample_rate]).to eq(44_100)
      data = MB::Sound.file_input(piece, resample: nil).then { |i| i.read(100_000).tap { i.close } }
      expect(data.length).to eq(2)
      expect((data[0].eq(level)).count_true).to eq(11_025)
      expect(data[0].length / 44_100.0).to be_within(0.011).of(0.25 + 0.15)
    end

    text, status = split(path)
    expect(status).not_to be_success
    expect(text).to include('two_01.wav exists; choose another folder with -o')
  end
end

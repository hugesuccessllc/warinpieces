require 'tmpdir'
require 'open3'
require 'rbconfig'
require 'fileutils'

# credit.rb runs at the top level and reads config.yml, readers.csv and audio/
# from the current directory, so each example builds a small project in a
# temporary directory and runs the script there as a subprocess. Every run
# passes --no-clipboard so the specs never touch the real clipboard on macOS.
RSpec.describe 'credit.rb' do
  script = File.expand_path('../credit.rb', __dir__)

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      FileUtils.mkdir_p(File.join(dir, 'audio'))
      File.write(File.join(dir, 'config.yml'), <<~YAML)
        default_reader: "Default Reader"
        reader_file: "readers.csv"
        start_year: 2026
        website: "https://example.test"
      YAML
      example.run
    end
  end

  def audio(*names)
    names.each { |name| FileUtils.touch(File.join(@dir, 'audio', name)) }
  end

  def readers(csv)
    File.write(File.join(@dir, 'readers.csv'), csv)
  end

  def described
    Dir.children(File.join(@dir, 'descriptions')).sort_by { |f| f.split('.').first(3).map(&:to_i) }
  rescue Errno::ENOENT
    []
  end

  def description(name)
    File.read(File.join(@dir, 'descriptions', name))
  end

  def run_credit(script, *args)
    out, err, status = Open3.capture3(RbConfig.ruby, script, '--no-clipboard', *args, chdir: @dir)
    [out + err, status.exitstatus]
  end

  it 'describes only the chapter of the latest recording by default' do
    audio('1.1.1.mp3', '1.2.1.mp3', '1.2.2.m4a')

    output, status = run_credit(script)

    expect(status).to eq(0)
    expect(output).to include('Processing 2 audio file(s)')
    expect(described).to eq(['1.2.1.txt', '1.2.2.txt'])
  end

  it 'describes every chapter with --all' do
    audio('1.1.1.mp3', '1.2.1.mp3', '1.2.2.m4a')

    run_credit(script, '--all')

    expect(described).to eq(['1.1.1.txt', '1.2.1.txt', '1.2.2.txt'])
  end

  it 'sorts chapters numerically, so 1.10.1 is later than 1.9.1' do
    audio('1.9.1.mp3', '1.10.1.mp3')

    run_credit(script)

    expect(described).to eq(['1.10.1.txt'])
  end

  it 'describes one named episode even when it is not in the latest chapter' do
    audio('1.1.1.mp3', '1.2.1.mp3')

    _output, status = run_credit(script, '1.1.1')

    expect(status).to eq(0)
    expect(described).to eq(['1.1.1.txt'])
  end

  it 'describes a file with an uppercase extension' do
    audio('9.9.9.M4A', '9.9.10.mp3')

    output, = run_credit(script, '--all')

    expect(output).to include('Describing 9.9.9.M4A')
    expect(described).to eq(['9.9.9.txt', '9.9.10.txt'])
  end

  it 'fills the template from the episode number, config and default reader' do
    audio('2.3.4.mp3')

    run_credit(script)

    text = description('2.3.4.txt')
    expect(text).to include('Part 2, Chapter 3, Sentence 4.')
    expect(text).to include('who started in 2026.')
    expect(text).to include('This episode was read by Default Reader.')
    expect(text).not_to include('Special thanks')
    expect(text).to include('For more information, visit https://example.test')
  end

  it 'thanks a guest reader named in readers.csv' do
    audio('1.1.3.mp3', '1.1.4.mp3')
    readers("episode,reader\n1.1.3,Claire Reynolds\n")

    run_credit(script)

    expect(description('1.1.3.txt')).to include(
      'This episode was read by Claire Reynolds. Special thanks to Claire Reynolds for contributing their voice to this project.'
    )
    expect(description('1.1.4.txt')).to include('This episode was read by Default Reader.')
  end

  it 'skips an existing description unless --force is given' do
    audio('1.1.1.mp3')
    run_credit(script)
    File.write(File.join(@dir, 'descriptions', '1.1.1.txt'), 'hand edited')

    output, = run_credit(script)
    expect(output).to include('Skipping 1.1.1.mp3')
    expect(description('1.1.1.txt')).to eq('hand edited')

    run_credit(script, '--force')
    expect(description('1.1.1.txt')).to include('Part 1, Chapter 1, Sentence 1.')
  end

  it 'does not mention the clipboard with --no-clipboard' do
    audio('1.1.1.mp3')

    output, = run_credit(script)

    expect(output).not_to match(/clipboard|pbcopy/)
  end

  it 'aborts when config.yml is missing' do
    File.delete(File.join(@dir, 'config.yml'))
    audio('1.1.1.mp3')

    output, status = run_credit(script)

    expect(status).to eq(1)
    expect(output).to include('Missing config file: config.yml')
  end

  it 'aborts when there are no audio files' do
    output, status = run_credit(script)

    expect(status).to eq(1)
    expect(output).to include('No audio files found in audio/')
  end

  it 'aborts on a malformed readers.csv header' do
    audio('1.1.1.mp3')
    readers("ep,who\n1.1.1,Someone\n")

    output, status = run_credit(script)

    expect(status).to eq(1)
    expect(output).to include('Malformed header in readers.csv')
  end

  it 'aborts on an episode id that is not part.chapter.sentence' do
    audio('1.1.1.mp3')

    output, status = run_credit(script, '1.1')

    expect(status).to eq(1)
    expect(output).to include('Invalid episode format: 1.1')
  end

  it 'aborts when the named episode has no audio file' do
    audio('1.1.1.mp3')

    output, status = run_credit(script, '1.1.2')

    expect(status).to eq(1)
    expect(output).to include('No audio file found for episode 1.1.2')
  end

  it 'prints usage when given more than one episode' do
    audio('1.1.1.mp3')

    output, status = run_credit(script, '1.1.1', '1.1.2')

    expect(status).to eq(1)
    expect(output).to include('Usage: credit.rb')
  end
end

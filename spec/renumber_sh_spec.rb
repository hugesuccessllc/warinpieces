require 'tmpdir'
require 'open3'
require 'timeout'

RSpec.describe 'renumber.sh' do
  script = File.expand_path('../renumber.sh', __dir__)

  # Runs the script with a hard time limit. When gawk is installed, `awk` is
  # shimmed to `gawk --posix`, which rejects GNU-only extensions that BSD awk
  # on macOS would not understand.
  def run_script(script, *args, dir:)
    env = {}
    if system('gawk --version > /dev/null 2>&1')
      shim = File.join(dir, 'shim')
      Dir.mkdir(shim) unless Dir.exist?(shim)
      File.write(File.join(shim, 'awk'), "#!/bin/sh\nexec gawk --posix \"$@\"\n")
      File.chmod(0o755, File.join(shim, 'awk'))
      env['PATH'] = "#{shim}:#{ENV['PATH']}"
    end

    Open3.popen3(env, script, *args, chdir: dir) do |stdin, stdout, stderr, wait|
      stdin.close
      unless wait.join(5)
        Process.kill('KILL', wait.pid)
        raise 'script did not exit within 5 seconds'
      end
      [stdout.read, stderr.read, wait.value.exitstatus]
    end
  end

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  def write(name, text)
    File.write(File.join(@dir, name), text)
  end

  def read(name)
    File.read(File.join(@dir, name))
  end

  it 'is a bash script that avoids constructs missing from bash 3.2' do
    text = File.read(script)
    expect(text.lines.first).to eq("#!/bin/bash\n")
    expect(text).not_to match(/(^|\s)\[\[\s/)
    expect(text).not_to match(/declare\s+-A|mapfile|readarray/)
    expect(text).not_to match(/\$\{[^}]*(,,|\^\^)/)
    expect(text).not_to match(/\b(gensub|strftime|systime|asort|asorti|PROCINFO)\b/)
  end

  it 'numbers the XX line as FIX and counts up from there' do
    write('in.txt', "1. a\nXX. b\n3. c\n4. d\n")

    _out, err, status = run_script(script, '35', 'in.txt', 'out.txt', dir: @dir)

    expect(status).to eq(0)
    expect(err).to eq('')
    expect(read('out.txt')).to eq("1. a\n35. b\n36. c\n37. d\n")
  end

  it 'leaves numbered lines before the XX line alone' do
    write('in.txt', "7. a\n9. b\nXX. c\n")

    run_script(script, '20', 'in.txt', 'out.txt', dir: @dir)

    expect(read('out.txt')).to eq("7. a\n9. b\n20. c\n")
  end

  it 'passes comments and blank lines through without counting them' do
    write('in.txt', "XX. a\n\n# Chapter 2\n3. b\n")

    run_script(script, '10', 'in.txt', 'out.txt', dir: @dir)

    expect(read('out.txt')).to eq("10. a\n\n# Chapter 2\n11. b\n")
  end

  it 'copies a file with no XX line unchanged' do
    write('in.txt', "1. a\n2. b\n")

    _out, _err, status = run_script(script, '9', 'in.txt', 'out.txt', dir: @dir)

    expect(status).to eq(0)
    expect(read('out.txt')).to eq("1. a\n2. b\n")
  end

  it 'leaves the input file unchanged' do
    write('in.txt', "1. a\nXX. b\n")

    run_script(script, '35', 'in.txt', 'out.txt', dir: @dir)

    expect(read('in.txt')).to eq("1. a\nXX. b\n")
  end

  it 'prints usage and exits 1 without exactly three arguments' do
    [[], ['35'], ['35', 'in.txt'], ['35', 'in.txt', 'out.txt', 'extra']].each do |args|
      _out, err, status = run_script(script, *args, dir: @dir)

      expect(status).to eq(1)
      expect(err).to include('Usage:')
    end
  end

  it 'rejects a FIX that is not a non-negative integer' do
    write('in.txt', "XX. a\n")

    ['x', '-3', '1.5', ''].each do |bad|
      _out, err, status = run_script(script, bad, 'in.txt', 'out.txt', dir: @dir)

      expect(status).to eq(1)
      expect(err).to include('FIX must be a non-negative integer')
    end
  end

  it 'reports a missing input file' do
    _out, err, status = run_script(script, '1', 'nope.txt', 'out.txt', dir: @dir)

    expect(status).to eq(1)
    expect(err).to include('No such file: nope.txt')
  end

  it 'refuses to use the same file for input and output, and does not truncate it' do
    write('same.txt', "XX. a\n")

    _out, err, status = run_script(script, '1', 'same.txt', 'same.txt', dir: @dir)

    expect(status).to eq(1)
    expect(err).to include('must be different files')
    expect(read('same.txt')).to eq("XX. a\n")
  end
end

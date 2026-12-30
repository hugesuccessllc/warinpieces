require 'tmpdir'
require 'open3'
require 'timeout'

RSpec.describe 'number.sh' do
  script = File.expand_path('../number.sh', __dir__)

  # Runs the script with a hard time limit, so a hang (the old behavior for a
  # trailing option with no value) fails the example instead of the suite.
  # When gawk is installed, `awk` is shimmed to `gawk --posix`, which rejects
  # GNU-only extensions that BSD awk on macOS would not understand.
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

  it 'numbers sentence lines from the given number and passes blanks and comments through' do
    write('in.txt', "# header\n\nfirst\n# Chapter 2\nsecond\n\nthird\n")

    _out, err, status = run_script(script, '-n', '5', '-i', 'in.txt', '-o', 'out.txt', dir: @dir)

    expect(status).to eq(0)
    expect(err).to eq('')
    expect(read('out.txt')).to eq("# header\n\n5. first\n# Chapter 2\n6. second\n\n7. third\n")
  end

  it 'accepts the long option names' do
    write('in.txt', "one\ntwo\n")

    _out, _err, status = run_script(script, '--number', '1', '--input', 'in.txt', '--output', 'out.txt', dir: @dir)

    expect(status).to eq(0)
    expect(read('out.txt')).to eq("1. one\n2. two\n")
  end

  it 'leaves the input file unchanged' do
    write('in.txt', "one\ntwo\n")

    run_script(script, '-n', '1', '-i', 'in.txt', '-o', 'out.txt', dir: @dir)

    expect(read('in.txt')).to eq("one\ntwo\n")
  end

  it 'prints usage and exits 1 when an option has no value, without hanging' do
    _out, err, status = run_script(script, '-n', dir: @dir)

    expect(status).to eq(1)
    expect(err).to include('Usage:')
  end

  it 'prints usage and exits 1 when a required option is missing' do
    write('in.txt', "one\n")

    _out, err, status = run_script(script, '-n', '1', '-i', 'in.txt', dir: @dir)

    expect(status).to eq(1)
    expect(err).to include('Usage:')
  end

  it 'rejects an unknown option' do
    _out, err, status = run_script(script, '--bogus', dir: @dir)

    expect(status).to eq(1)
    expect(err).to include('Unknown option: --bogus')
  end

  it 'rejects a number that is not a non-negative integer' do
    write('in.txt', "one\n")

    ['x1', '-3', '1.5'].each do |bad|
      _out, err, status = run_script(script, '-n', bad, '-i', 'in.txt', '-o', 'out.txt', dir: @dir)

      expect(status).to eq(1)
      expect(err).to include('NUMBER must be a non-negative integer')
    end
  end

  it 'reports a missing input file' do
    _out, err, status = run_script(script, '-n', '1', '-i', 'nope.txt', '-o', 'out.txt', dir: @dir)

    expect(status).to eq(1)
    expect(err).to include('No such file: nope.txt')
  end

  it 'refuses to use the same file for input and output, and does not truncate it' do
    write('same.txt', "one\ntwo\n")

    _out, err, status = run_script(script, '-n', '1', '-i', 'same.txt', '-o', 'same.txt', dir: @dir)

    expect(status).to eq(1)
    expect(err).to include('must be different files')
    expect(read('same.txt')).to eq("one\ntwo\n")
  end
end

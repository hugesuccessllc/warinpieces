require 'stringio'
require 'tmpdir'
require_relative '../seed_issues'

RSpec.describe 'seed_issues.rb' do
  let(:manifest) do
    {
      'umbrella' => { 'key' => 'roadmap', 'title' => 'Roadmap', 'body' => 'Start with {{spike}}. Then {{e1}}.' },
      'epics' => [
        { 'key' => 'e1', 'title' => 'Epic 1', 'body' => 'First epic.',
          'tasks' => [
            { 'key' => 't1', 'title' => 'Task 1', 'body' => 'Do one.' },
            { 'key' => 'spike', 'title' => 'Spike', 'body' => 'Check it.', 'first' => true }
          ] }
      ],
      'decisions' => [{ 'key' => 'd1', 'title' => 'Decide', 'body' => 'See {{t1}}.' }],
      'extras' => [{ 'key' => 'x1', 'title' => 'Extra', 'body' => 'Extra work.' }],
      'comments' => [{ 'issue' => 3, 'body' => 'Related: {{spike}}.' }],
      'human_todo' => ['Add labels.']
    }
  end

  # A stand-in for the gh wrapper that records what would be written.
  class FakeClient
    attr_reader :created, :updated, :commented

    def initialize(existing: [], comments: {})
      @existing = existing
      @comments = comments
      @created = []
      @updated = {}
      @commented = []
      @next = (existing.map { |i| i['number'] }.max || 0) + 1
    end

    def issues = @existing

    def create(title, body)
      number = @next
      @next += 1
      @created << [number, title, body]
      number
    end

    def update(number, body)
      @updated[number] = body
    end

    def comment_bodies(number) = @comments.fetch(number, [])

    def comment(number, body)
      @commented << [number, body]
    end
  end

  def run_with(manifest, client, create:)
    out = StringIO.new
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'm.yml')
      File.write(path, YAML.dump(manifest))
      result = SeedIssues.run(manifest_path: path, repo: 'o/r', create: create, out: out, client: client, pause: 0)
      [result, out.string]
    end
  end

  describe '.items' do
    it 'puts the spike first, then epics, tasks, decisions, extras, and the umbrella last' do
      keys = SeedIssues.items(manifest).map(&:key)

      expect(keys).to eq(%w[spike e1 t1 d1 x1 roadmap])
    end

    it 'gives an epic its task keys and the umbrella its epic keys' do
      all = SeedIssues.items(manifest).to_h { |i| [i.key, i] }

      expect(all['e1'].children).to eq(%w[t1 spike])
      expect(all['roadmap'].children).to eq(%w[e1])
    end
  end

  describe '.validate' do
    it 'accepts a consistent manifest' do
      expect(SeedIssues.validate(SeedIssues.items(manifest))).to eq([])
    end

    it 'reports duplicate keys and titles' do
      manifest['extras'] << { 'key' => 'x1', 'title' => 'Extra', 'body' => 'Again.' }

      problems = SeedIssues.validate(SeedIssues.items(manifest))

      expect(problems).to include('duplicate key: x1', 'duplicate title: Extra')
    end

    it 'reports a reference to an unknown key' do
      manifest['extras'] << { 'key' => 'x2', 'title' => 'Other', 'body' => 'See {{nope}}.' }

      expect(SeedIssues.validate(SeedIssues.items(manifest))).to include('x2 refers to unknown key nope')
    end

    it 'reports a blank body' do
      manifest['extras'] << { 'key' => 'x2', 'title' => 'Other', 'body' => '  ' }

      expect(SeedIssues.validate(SeedIssues.items(manifest))).to include('blank body: x2')
    end
  end

  describe '.resolve' do
    it 'turns known keys into issue numbers and leaves a marker for unknown ones' do
      expect(SeedIssues.resolve('See {{a}} and {{b}}.', { 'a' => 12 })).to eq('See #12 and (link pending).')
    end
  end

  describe '.final_body' do
    it 'appends a task list to an epic' do
      all = SeedIssues.items(manifest)
      by_key = all.to_h { |i| [i.key, i] }
      body = SeedIssues.final_body(by_key['e1'], by_key, { 't1' => 5, 'spike' => 4 })

      expect(body).to eq("First epic.\n\n## Tasks\n- [ ] #5 Task 1\n- [ ] #4 Spike")
    end
  end

  describe '.run' do
    it 'writes nothing in a dry run and prints estimated numbers' do
      client = FakeClient.new(existing: [{ 'number' => 10, 'title' => 'Old', 'body' => '' }])

      ok, output = run_with(manifest, client, create: false)

      expect(ok).to be(true)
      expect(client.created).to be_empty
      expect(client.updated).to be_empty
      expect(client.commented).to be_empty
      expect(output).to include('Dry run', '[+] #11 Spike', '6 issue(s) would be created')
      expect(output).to include('Only the repo owner can do these', 'Add labels.')
    end

    it 'counts pull requests when estimating numbers, since they share the sequence' do
      client = FakeClient.new(existing: [{ 'number' => 12, 'title' => 'Some PR', 'body' => '', 'pr' => true }])

      _ok, output = run_with(manifest, client, create: false)

      expect(output).to include('[+] #13 Spike')
    end

    it 'does not match an existing pull request by title' do
      client = FakeClient.new(existing: [{ 'number' => 12, 'title' => 'Spike', 'body' => '', 'pr' => true }])

      _ok, output = run_with(manifest, client, create: false)

      expect(output).to include('[+] #13 Spike')
      expect(output).not_to include('already exists')
    end

    it 'creates every issue in order, then edits the epic and umbrella with their links' do
      client = FakeClient.new(existing: [{ 'number' => 10, 'title' => 'Old', 'body' => '' }])

      ok, = run_with(manifest, client, create: true)

      expect(ok).to be(true)
      expect(client.created.map { |_, title, _| title }).to eq(['Spike', 'Epic 1', 'Task 1', 'Decide', 'Extra', 'Roadmap'])
      expect(client.created.first[0]).to eq(11)
      expect(client.updated.keys).to contain_exactly(12, 16)
      expect(client.updated[12]).to include('- [ ] #13 Task 1', '- [ ] #11 Spike')
      expect(client.updated[16]).to include('Start with #11. Then #12.', '- [ ] #12 Epic 1')
      expect(client.updated[14]).to be_nil
    end

    it 'resolves a reference to an earlier issue when it creates the later one' do
      client = FakeClient.new

      run_with(manifest, client, create: true)

      expect(client.created.find { |_, t, _| t == 'Roadmap' }[2]).to include('Start with #1. Then #2.')
      expect(client.created.find { |_, t, _| t == 'Decide' }[2]).to eq('See #3.')
    end

    it 'creates with a marker for a reference to a later issue, then edits it once the number is known' do
      manifest['extras'][0]['body'] = 'Part of {{roadmap}}.'
      client = FakeClient.new

      run_with(manifest, client, create: true)

      expect(client.created.find { |_, t, _| t == 'Extra' }[2]).to eq('Part of (link pending).')
      expect(client.updated[5]).to eq('Part of #6.')
    end

    it 'does not create an issue whose title already exists' do
      existing = [{ 'number' => 7, 'title' => 'Spike', 'body' => 'Check it.' }]
      client = FakeClient.new(existing: existing)

      _ok, output = run_with(manifest, client, create: true)

      expect(client.created.map { |_, title, _| title }).not_to include('Spike')
      expect(output).to include('[=] Spike already exists as #7')
    end

    it 'comments once, and skips a comment that is already there' do
      client = FakeClient.new
      run_with(manifest, client, create: true)
      expect(client.commented.size).to eq(1)
      expect(client.commented.first[0]).to eq(3)
      expect(client.commented.first[1]).to eq('Related: #1.')

      again = FakeClient.new(comments: { 3 => ['Related: #1.'] })
      run_with(manifest, again, create: true)
      expect(again.commented).to be_empty
    end

    it 'stops and reports problems without writing when the manifest is invalid' do
      manifest['extras'] << { 'key' => 'x2', 'title' => 'Other', 'body' => 'See {{nope}}.' }
      client = FakeClient.new

      ok, output = run_with(manifest, client, create: true)

      expect(ok).to be(false)
      expect(client.created).to be_empty
      expect(output).to include('refers to unknown key nope')
    end
  end

  describe 'the real manifest' do
    it 'is consistent and starts with the Buzzsprout spike' do
      real = SeedIssues.load_manifest(File.expand_path('../issue-manifest.yml', __dir__))
      all = SeedIssues.items(real)

      expect(SeedIssues.validate(all)).to eq([])
      expect(all.first.title).to start_with('[Epic 4] Spike')
      expect(all.last.kind).to eq(:umbrella)
    end
  end
end

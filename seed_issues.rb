#!/usr/bin/env ruby
# frozen_string_literal: true

# seed_issues.rb: create GitHub issues from a manifest, idempotently.
# Usage: ruby seed_issues.rb [--manifest FILE] [--repo OWNER/NAME] [--create]
#
# Without --create it is a dry run: it reads the repo's existing issues and
# prints every issue it would create, with estimated numbers, and writes
# nothing. With --create it opens the issues and then edits each epic and the
# umbrella issue to add a task list linking its children.
#
# An issue whose title already exists is not created again, so a re-run only
# fills in what is missing. Issue bodies may refer to other manifest entries
# as {{key}}, which becomes #NUMBER once that issue exists.
#
# It uses only what a public contributor can do: open issues, comment, and
# edit its own issues. Labels, native sub-issue links, assignees and closing
# issues need write access, so they are printed as a to-do list at the end.

require 'json'
require 'open3'
require 'optparse'
require 'yaml'

module SeedIssues
  DEFAULT_REPO = 'hugesuccessllc/warinpieces'
  DEFAULT_MANIFEST = 'issue-manifest.yml'
  PENDING = '(link pending)'
  REF = /\{\{(\w+)\}\}/
  PAUSE_SECONDS = 1.5

  Item = Struct.new(:key, :kind, :title, :body, :children, keyword_init: true)

  module_function

  def load_manifest(path)
    YAML.safe_load_file(path)
  end

  # Items in creation order: the first-flagged spike, the epics, the tasks,
  # the decisions, the extras, then the umbrella.
  def items(manifest)
    spike = nil
    tasks = []
    epics = manifest.fetch('epics').map do |epic|
      children = epic.fetch('tasks').map do |task|
        item = Item.new(key: task.fetch('key'), kind: :task, title: task.fetch('title'), body: task.fetch('body'))
        task['first'] ? spike = item : tasks << item
        item.key
      end
      Item.new(key: epic.fetch('key'), kind: :epic, title: epic.fetch('title'), body: epic.fetch('body'),
               children: children)
    end

    decisions = simple_items(manifest.fetch('decisions'), :decision)
    extras = simple_items(manifest.fetch('extras'), :extra)
    umbrella = manifest.fetch('umbrella')
    umbrella_item = Item.new(key: umbrella.fetch('key'), kind: :umbrella, title: umbrella.fetch('title'),
                             body: umbrella.fetch('body'), children: epics.map(&:key))

    [spike].compact + epics + tasks + decisions + extras + [umbrella_item]
  end

  def simple_items(list, kind)
    list.map { |e| Item.new(key: e.fetch('key'), kind: kind, title: e.fetch('title'), body: e.fetch('body')) }
  end

  # Returns a list of problems, empty when the manifest is consistent.
  def validate(items)
    problems = []
    keys = items.map(&:key)
    (keys.group_by { |k| k }.select { |_, v| v.size > 1 }.keys).each { |k| problems << "duplicate key: #{k}" }
    titles = items.map(&:title)
    (titles.group_by { |t| t }.select { |_, v| v.size > 1 }.keys).each { |t| problems << "duplicate title: #{t}" }

    items.each do |item|
      problems << "blank title: #{item.key}" if item.title.to_s.strip.empty?
      problems << "blank body: #{item.key}" if item.body.to_s.strip.empty?
      item.body.to_s.scan(REF).flatten.each do |ref|
        problems << "#{item.key} refers to unknown key #{ref}" unless keys.include?(ref)
      end
    end
    problems
  end

  def resolve(text, numbers)
    text.gsub(REF) { numbers[Regexp.last_match(1)] ? "##{numbers[Regexp.last_match(1)]}" : PENDING }
  end

  def children_list(item, by_key, numbers)
    return '' unless item.children

    heading = item.kind == :umbrella ? '## Epics' : '## Tasks'
    lines = item.children.map do |key|
      child = by_key.fetch(key)
      number = numbers[key]
      "- [ ] #{number ? "##{number}" : PENDING} #{child.title}"
    end
    "\n\n#{heading}\n#{lines.join("\n")}"
  end

  def final_body(item, by_key, numbers)
    resolve(item.body.rstrip, numbers) + children_list(item, by_key, numbers)
  end

  class GhError < StandardError; end

  # Thin wrapper around `gh api`. Arguments are passed as an array, so nothing
  # goes through a shell.
  class Client
    def initialize(repo)
      @repo = repo
    end

    def issues
      out = gh('api', '--paginate', "repos/#{@repo}/issues?state=all&per_page=100",
               '--jq', '.[] | {number, title, body, pr: (.pull_request != null)}')
      out.lines.map { |line| JSON.parse(line) }
    end

    def create(title, body)
      JSON.parse(gh('api', '-X', 'POST', "repos/#{@repo}/issues", '-f', "title=#{title}", '-f', "body=#{body}"))
          .fetch('number')
    end

    def update(number, body)
      gh('api', '-X', 'PATCH', "repos/#{@repo}/issues/#{number}", '-f', "body=#{body}")
    end

    def comment_bodies(number)
      out = gh('api', '--paginate', "repos/#{@repo}/issues/#{number}/comments", '--jq', '.[] | .body | @json')
      out.lines.map { |line| JSON.parse(line) }
    end

    def comment(number, body)
      gh('api', '-X', 'POST', "repos/#{@repo}/issues/#{number}/comments", '-f', "body=#{body}")
    end

    private

    def gh(*args)
      out, err, status = Open3.capture3('gh', *args)
      raise GhError, "gh #{args.first(3).join(' ')} failed: #{err.strip}" unless status.success?

      out
    end
  end

  def run(manifest_path:, repo:, create:, out: $stdout, client: Client.new(repo), pause: PAUSE_SECONDS)
    manifest = load_manifest(manifest_path)
    all = items(manifest)
    problems = validate(all)
    unless problems.empty?
      problems.each { |p| out.puts "[!] #{p}" }
      return false
    end

    by_key = all.to_h { |i| [i.key, i] }
    existing = client.issues
    # Issues and pull requests share one number sequence, so both count toward
    # the estimate, but only issues can match a title.
    by_title = existing.reject { |i| i['pr'] }.to_h { |i| [i['title'], i] }
    next_number = (existing.map { |i| i['number'] }.max || 0) + 1
    numbers = {}
    created = []
    sent_bodies = {}

    out.puts(create ? "[*] Creating issues in #{repo}" : "[*] Dry run for #{repo}. Nothing is written. Numbers are estimates.")

    all.each do |item|
      if (found = by_title[item.title])
        numbers[item.key] = found['number']
        out.puts "[=] #{item.title} already exists as ##{found['number']}"
        next
      end

      if create
        sent_bodies[item.key] = resolve(item.body.rstrip, numbers)
        number = client.create(item.title, sent_bodies[item.key])
        sleep(pause)
      else
        number = next_number
        next_number += 1
      end
      numbers[item.key] = number
      created << item
      out.puts "[+] ##{number} #{item.title}"
    end

    if create
      all.each do |item|
        wanted = final_body(item, by_key, numbers)
        current = sent_bodies[item.key] || by_title.dig(item.title, 'body').to_s
        next if current.strip == wanted.strip

        number = numbers.fetch(item.key)
        begin
          client.update(number, wanted)
          sleep(pause)
          out.puts "[~] Updated ##{number} with resolved links"
        rescue GhError => e
          out.puts "[!] Could not update ##{number}: #{e.message}"
        end
      end
    else
      all.each do |item|
        out.puts "\n----- ##{numbers[item.key]} #{item.title}\n#{final_body(item, by_key, numbers)}"
      end
    end

    post_comments(manifest.fetch('comments', []), client, create, out, pause, numbers)
    print_human_todo(manifest.fetch('human_todo', []), out)
    out.puts "\n[*] #{created.size} issue(s) #{create ? 'created' : 'would be created'}, #{all.size - created.size} already existed"
    true
  end

  def post_comments(comments, client, create, out, pause, numbers)
    comments.each do |entry|
      number = entry.fetch('issue')
      body = resolve(entry.fetch('body').rstrip, numbers)
      if create
        if client.comment_bodies(number).include?(body)
          out.puts "[=] Comment already on ##{number}"
        else
          client.comment(number, body)
          sleep(pause)
          out.puts "[+] Commented on ##{number}"
        end
      else
        out.puts "\n----- would comment on ##{number}\n#{body}"
      end
    end
  end

  def print_human_todo(todo, out)
    return if todo.empty?

    out.puts "\n[*] Only the repo owner can do these:"
    todo.each { |line| out.puts "    - #{line}" }
  end
end

if __FILE__ == $PROGRAM_NAME
  manifest = SeedIssues::DEFAULT_MANIFEST
  repo = SeedIssues::DEFAULT_REPO
  create = false

  OptionParser.new do |opts|
    opts.banner = 'Usage: ruby seed_issues.rb [--manifest FILE] [--repo OWNER/NAME] [--create]'
    opts.on('--manifest FILE', "Manifest to read (default #{SeedIssues::DEFAULT_MANIFEST})") { |f| manifest = f }
    opts.on('--repo OWNER/NAME', "Repository (default #{SeedIssues::DEFAULT_REPO})") { |r| repo = r }
    opts.on('--create', 'Create the issues. Without it, only print what would happen') { create = true }
  end.parse!

  abort "No such manifest: #{manifest}" unless File.exist?(manifest)

  begin
    exit(SeedIssues.run(manifest_path: manifest, repo: repo, create: create) ? 0 : 1)
  rescue SeedIssues::GhError => e
    abort e.message
  end
end

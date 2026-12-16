# Check a staged Studio copy against its idle snapshot, never export device keys,
# the Dev browser profile, pending host handles or old execution receipts.
require 'json'
require 'digest'
require 'fileutils'
stage, backup = ARGV
data = File.join(stage, 'Library/Application Support/Chatterbox')
workspace = File.join(stage, 'Chatterbox')
original = File.join(Dir.home, 'Library/Application Support/Chatterbox Dev')
def load_record(path)
  JSON.parse(File.read(path))
end
def verify(ok, message)
  abort(message) unless ok
end
verify(File.directory?(data) && File.directory?(workspace), 'Missing staged workspace')
allowed = %w[AGENTS.md Attachments ChatCategories.json ContextTags.json Conversations Hubs.json SpaceNames.json SpaceIcons.json ToolConnectors.json ToolScopes.json desk.json runtime-state.json]
verify((Dir.children(data) - allowed).empty?, 'Unexpected data in staged Studio service')
manifest = load_record(File.join(stage, 'verified.json'))
verify(!manifest.empty?, 'Expected a populated Studio workspace')
paths = Dir[File.join(data,'Conversations/*.json')]
verify(paths.map{|p|File.basename(p,'.json')}.sort == manifest.keys.sort, 'Unexpected threads')
verify(Dir[File.join(original,'Conversations/*.json')].size == paths.size, 'Studio thread list changed')
paths.each do |p|
  rel = File.join('Conversations',File.basename(p))
  verify(FileUtils.compare_file(File.join(backup,rel),File.join(original,rel)), 'A Studio conversation changed since backup')
  source = load_record(File.join(backup,rel))
  record = load_record(p)
  %w[id items title assistantID activeBackend hubID].each do |key|
    verify(record[key]==source[key], "Thread #{key} mismatch")
  end
  verify(!record['claudeSessionID'] && !record.dig('codex','threadId') && !record.dig('gemini','sessionId'), 'A provider handle is still shared')
  verify(record.keys.none?{|k| k.end_with?('Host') || k.start_with?('pending') || k=='turnStartedAt'}, 'Live state in import')
  verify([record['chatFolder'],record['hubFolder'],record.dig('codex','folder')].compact.all?{|f| f.start_with?(Dir.home+'/Chatterbox/') && !f.split('/').include?('..') && File.directory?(File.join(stage,f.delete_prefix(Dir.home+'/')))}, 'Invalid working folder')
end
verify(FileUtils.compare_file(File.join(original,'desk.json'),File.join(backup,'desk.json')), 'Desk changed since backup')
desk = load_record(File.join(data,'desk.json'))
verify(desk == load_record(File.join(backup,'desk.json')), 'Desk import differs')
verify(desk['agents'].all?{|agent|manifest.key?(agent['sessionID']) && agent['watchers'].to_a.empty?}, 'Agent link or watcher mismatch')
state = load_record(File.join(data,'runtime-state.json'))
verify(state['commands'].empty? && state['events'].empty? && state['draftByChat']==load_record(File.join(original,'runtime-state.json'))['draftByChat'], 'Invalid runtime state')
hashes = load_record(File.join(stage,'Library/Application Support/Chatterbox Studio Sync/Production/received.json'))
verify(!hashes.empty? && hashes.all?{|f,h| f.start_with?('Chatterbox/', 'Library/Application Support/Chatterbox/') && !f.split('/').include?('..') && Digest::SHA256.file(File.join(stage,f)).hexdigest==h},'Workspace verification failed')
puts "Verified #{paths.size} threads, #{desk['agents'].size} agents and #{hashes.size} reference files."

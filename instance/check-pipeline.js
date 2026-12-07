/*
 * ACC Ingest Bridge - read-only health check of the instance side. Changes nothing.
 * Run in: System Definition > Scripts - Background, scope "global".
 * Optional: set AGENT_NAME to your agent (e.g. 'Agent_MAC...') to focus on one laptop.
 */
var AGENT_NAME = '';
var HOURS = 24;

var R = [];
function say(m) { R.push(m); }
function count(table, q) { var a = new GlideAggregate(table); if (!a.isValid()) return 'n/a'; if (q) a.addEncodedQuery(q); a.addAggregate('COUNT'); a.query(); return a.next() ? a.getAggregate('COUNT') : 0; }
var since = gs.hoursAgo(HOURS);

say('== Hermes (the reason the bridge exists)');
var svc = {};
var hc = new GlideRecord('hermes_cluster_config');
if (hc.isValid()) { hc.query(); while (hc.next()) { var n = hc.getDisplayValue('service_id'); svc[n] = (svc[n] || 0) + 1; } }
for (var s in svc) say('  ' + s + ': ' + svc[s] + ' cluster(s)');
say('  hermes-internal: ' + (svc['hermes-internal'] ? svc['hermes-internal'] + ' cluster(s) - Hermes path may work without the bridge' : 'NO cluster -> the bridge is needed'));
var ks = new GlideRecord('sys_kafka_stream');
if (ks.isValid()) { ks.addEncodedQuery('nameLIKEShadow AI^ORnameLIKECnC'); ks.query(); while (ks.next()) say('  stream "' + ks.getValue('name') + '" active=' + ks.getValue('active')); }

say('== Ingest bridge endpoint');
var d = new GlideRecord('sys_ws_definition');
d.addQuery('service_id', 'aict_ingest_bridge'); d.addQuery('namespace', 'sn_acc_shadow_ai'); d.query();
say(d.next() ? '  present: /api/sn_acc_shadow_ai/aict_ingest_bridge/ingest active=' + d.getValue('active') : '  MISSING: run instance/setup-instance.js');
var bl = new GlideRecord('syslog');
bl.addQuery('sys_created_on', '>=', since); bl.addQuery('message', 'STARTSWITH', '[AICTIngestBridge]'); bl.orderByDesc('sys_created_on'); bl.setLimit(5); bl.query();
var nb = 0; while (bl.next()) { nb++; say('  ' + bl.getValue('sys_created_on') + ' UTC  ' + bl.getValue('message').substring(0, 120)); }
if (!nb) say('  no bridge deliveries in the last ' + HOURS + 'h');

say('== Agents (Agent Client Collector)');
var ag = new GlideRecord('sn_agent_cmdb_ci_agent');
if (AGENT_NAME) ag.addQuery('name', AGENT_NAME);
ag.orderByDesc('sys_updated_on'); ag.setLimit(5); ag.query();
while (ag.next()) {
    var st = '';
    var ext = new GlideRecord('sn_agent_ci_extended_info');
    if (ext.get(ag.getValue('agent_extended_info'))) st = ext.getDisplayValue('status');
    say('  ' + ag.getValue('name') + '  agent_id=' + ag.getValue('agent_id') + '  status=' + (st || '?') +
        '  (stays "Registered" without Hermes; that is expected)');
}
var ps = new GlideRecord('sn_acc_shadow_ai_ai_proxy_status');
if (ps.isValid()) { ps.orderByDesc('sys_updated_on'); ps.setLimit(3); ps.query(); while (ps.next()) say('  AI proxy status updated ' + ps.getValue('sys_updated_on') + ' UTC'); }

say('== Captured AI traffic (sn_acc_shadow_ai_*), last ' + HOURS + 'h');
say('  conversations: ' + count('sn_acc_shadow_ai_conversation', 'sys_created_on>=' + since) +
    ', requests: ' + count('sn_acc_shadow_ai_request', 'sys_created_on>=' + since));
var c = new GlideRecord('sn_acc_shadow_ai_conversation');
c.addQuery('sys_updated_on', '>=', since); c.orderByDesc('sys_updated_on'); c.setLimit(5); c.query();
while (c.next()) say('  ' + c.getValue('sys_updated_on') + ' UTC  ' + c.getValue('domain') + '  provider=' + c.getValue('llm_provider') +
    '  agent=' + c.getDisplayValue('agent') + '  requests=' + count('sn_acc_shadow_ai_request', 'conversation=' + c.getUniqueValue()));

say('== Shadow AI Detection (what AI Control Tower shows)');
var app = new GlideRecord('sys_scope');
say('  versions: sn_shadow_ai ' + (app.get('scope', 'sn_shadow_ai') ? app.getValue('version') : 'missing') +
    ', sn_acc_shadow_ai ' + (app.get('scope', 'sn_acc_shadow_ai') ? app.getValue('version') : 'missing'));
var src = new GlideRecord('sn_shadow_ai_source_connection');
src.orderByDesc('active');  // after a 2.1.x pull-to-push migration there can be an inactive pull and an active push row
src.query();
var found = false;
while (src.next()) { if (src.getDisplayValue('source_type') == 'Agent Client Collector') { found = true; break; } }
if (!found) say('  NO "Agent Client Collector" source connection: configure it in Shadow AI Detection');
else {
    say('  ACC source connection active=' + src.getValue('active') + ', loader job: ' + src.getDisplayValue('scheduled_job'));
    if (src.isValidField('ingestion_mode')) {  // Shadow AI Detection 2.1.x and later
        var mode = src.getValue('ingestion_mode') || 'pull';
        say('  ACC ingestion mode: ' + mode + (mode == 'push'
            ? '  -> PROBLEM: push reads the Hermes stream, which the bridge bypasses. Bridged traffic will not load (docs/known-issues.md #19)'
            : '  (scheduled import; this is what the bridge needs)'));
    }
    var ist = new GlideRecord('sn_shadow_ai_ingestion_state');
    ist.addQuery('source_connection', src.getUniqueValue()); ist.query();
    if (ist.next()) say('  loader watermark: ' + ist.getValue('watermark') + ' UTC (traffic after this loads on the next run)');
    var tr = new GlideRecord('sys_trigger');
    tr.addQuery('name', src.getDisplayValue('scheduled_job')); tr.query();
    if (tr.next()) say('  next loader run: ' + tr.getValue('next_action') + ' UTC (or run instance/run-loader-now.js)');
}
say('  prompt collection: ' + gs.getProperty('sn_shadow_ai.prompt_collection.enabled', '(unset)'));
say('  usage events (' + HOURS + 'h): ' + count('sn_shadow_ai_usage_event', 'sys_created_on>=' + since) +
    ', prompt events: ' + count('sn_shadow_ai_prompt_event', 'sys_created_on>=' + since));
var ob = new GlideRecord('sn_shadow_ai_observation');
ob.orderByDesc('last_detected'); ob.setLimit(5); ob.query();
while (ob.next()) say('  observation ' + ob.getValue('number') + '  ' + ob.getDisplayValue('registry_domain') + ' (' + ob.getValue('url_domain') +
    ')  last detected ' + ob.getValue('last_detected') + ' UTC  status=' + ob.getDisplayValue('status'));
var lg = new GlideRecord('syslog');
lg.addQuery('sys_created_on', '>=', since); lg.addQuery('source', 'sn_shadow_ai'); lg.addQuery('message', 'STARTSWITH', 'AccDataLoader: run complete');
lg.orderByDesc('sys_created_on'); lg.setLimit(3); lg.query();
while (lg.next()) say('  ' + lg.getValue('sys_created_on') + ' UTC  ' + lg.getValue('message').substring(0, 140));

say('== Domain registry check (loader only loads domains it knows)');
var doms = ['chatgpt.com', 'gemini.google.com', 'copilot.microsoft.com'];
for (var i = 0; i < doms.length; i++) {
    var rd = new GlideRecord('sn_shadow_ai_registry_domain');
    rd.addQuery('domain_pattern', doms[i]); rd.query();
    say('  ' + doms[i] + ': ' + (rd.next() ? rd.getDisplayValue('match_type') + ' (' + rd.getValue('name') + ')' : 'NOT in registry -> conversations on it will not reach AI Control Tower'));
}
gs.print('\n' + R.join('\n'));

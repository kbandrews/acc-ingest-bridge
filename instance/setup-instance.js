/*
 * ACC Ingest Bridge - instance setup (demo workaround, not a ServiceNow product).
 *
 * Run in: System Definition > Scripts - Background, scope "global", as an admin.
 * Safe to run more than once: it only changes what is missing, and prints what it did.
 * Set OPTIONS first. Leave DRY_RUN = true for a first look; set it to false to apply.
 */
var DRY_RUN = true;
var OPTIONS = {
    createIngestBridge: true,      // Scripted REST endpoint the laptop bridge posts to (required)
    fixAppAccess: true,            // let the ACC framework create its policies (sn_agent_policy etc.)
    enablePromptCollection: true,  // store prompt + response text in Shadow AI Detection
    fixGlideDigest: true           // only acts if the getSHA256Base64String bug is present (see docs)
};

var REPORT = [];
function say(m) { REPORT.push(m); }

function scopeId(name) {
    var s = new GlideRecord('sys_scope');
    return s.get('scope', name) ? s.getUniqueValue() : null;
}

// ------------------------------------------------------------------ 1. prerequisites
say('== Prerequisites');
var needed = { sn_acc_shadow_ai: 'Agent Client Collector for AI Control Tower', sn_agent: 'Agent Client Collector Framework',
               sn_shadow_ai: 'Shadow AI Detection', sn_aict: 'AI Control Tower', sn_itom_cloud_svc: 'ITOM Cloud Services Core' };
var missing = [];
for (var sc in needed) {
    var g = new GlideRecord('sys_scope');
    if (g.get('scope', sc)) say('  OK   ' + needed[sc] + ' (' + sc + ') ' + g.getValue('version'));
    else { say('  MISSING ' + needed[sc] + ' (' + sc + ')'); missing.push(sc); }
}
say('  gateway (sn_itom_cloud_svc.itomgateway_url): ' + gs.getProperty('sn_itom_cloud_svc.itomgateway_url', '(not set)'));

// Is the bridge even needed? It is when hermes-internal has no cluster.
var hermesInternal = 0;
var hc = new GlideRecord('hermes_cluster_config');
if (hc.isValid()) {
    hc.addQuery('service_id.name', 'hermes-internal');
    hc.query();
    hermesInternal = hc.getRowCount();
}
// Shadow AI Detection 2.1.x can move ACC ingestion from pull (scheduled import) to push (Hermes
// stream). The bridge bypasses Hermes, so it needs pull. Report only; this script never changes it.
var accSrc = new GlideRecord('sn_shadow_ai_source_connection');
if (accSrc.isValid() && accSrc.isValidField('ingestion_mode')) {
    accSrc.addQuery('source_type', 'acc');
    accSrc.addActiveQuery();
    accSrc.query();
    if (!accSrc.next()) say('  ACC source connection: none active (configure one in Shadow AI Detection)');
    else {
        var accMode = accSrc.getValue('ingestion_mode') || 'pull';
        say('  ACC source connection ingestion mode: ' + accMode +
            (accMode == 'push' ? '  -> PROBLEM: the bridge needs pull; see docs/known-issues.md #19' : '  (OK for the bridge)'));
    }
}
say('  hermes-internal clusters: ' + hermesInternal +
    (hermesInternal ? '  -> Hermes looks provisioned; you may not need the bridge (see README "Do I need this?")'
                    : '  -> not provisioned: agent data cannot reach the instance without the bridge'));

if (missing.indexOf('sn_acc_shadow_ai') > -1) {
    say('STOP: install "Agent Client Collector for AI Control Tower" first.');
} else {
    // ------------------------------------------------------------------ 2. ingest bridge endpoint
    if (OPTIONS.createIngestBridge) {
        say('== Ingest bridge REST endpoint');
        var SCOPE = scopeId('sn_acc_shadow_ai');
        var d = new GlideRecord('sys_ws_definition');
        d.addQuery('service_id', 'aict_ingest_bridge');
        d.addQuery('namespace', 'sn_acc_shadow_ai');
        d.query();
        if (d.next()) {
            say('  already exists: /api/sn_acc_shadow_ai/aict_ingest_bridge/ingest (' + d.getUniqueValue() + ')');
        } else if (DRY_RUN) {
            say('  WOULD CREATE: POST /api/sn_acc_shadow_ai/aict_ingest_bridge/ingest in scope sn_acc_shadow_ai');
        } else {
            d.initialize();
            d.setValue('name', 'AICT Ingest Bridge (Hermes bypass)');
            d.setValue('service_id', 'aict_ingest_bridge');
            d.setValue('namespace', 'sn_acc_shadow_ai');
            d.setValue('base_uri', '/api/sn_acc_shadow_ai/aict_ingest_bridge');
            d.setValue('is_versioned', false);
            d.setValue('active', true);
            d.setValue('consumes', 'application/json');
            d.setValue('produces', 'application/json');
            d.setValue('short_description', 'Demo workaround: accepts ai-proxy /ingest payloads and hands them to ' +
                'AIGDiscoveryDispatcher, bypassing the unprovisioned hermes-internal Kafka path. Remove when Hermes is provisioned.');
            d.setValue('sys_scope', SCOPE);
            d.setValue('sys_package', SCOPE);
            var did = d.insert();
            var o = new GlideRecord('sys_ws_operation');
            o.initialize();
            o.setValue('web_service_definition', did);
            o.setValue('name', 'ingest');
            o.setValue('http_method', 'POST');
            o.setValue('relative_path', '/ingest');
            o.setValue('requires_authentication', true);
            o.setValue('requires_acl_authorization', true);
            o.setValue('requires_snc_internal_role', true);
            o.setValue('consumes', 'application/json');
            o.setValue('produces', 'application/json');
            o.setValue('active', true);
            o.setValue('sys_scope', SCOPE);
            o.setValue('sys_package', SCOPE);
            o.setValue('operation_script',
                "(function process(request, response) {\n" +
                "    // Demo workaround for missing hermes-internal: feed /ingest payloads straight to the\n" +
                "    // same dispatcher the 'ACC Shadow AI Inbound Stream' Kafka consumer would call.\n" +
                "    var raw = request.body.dataString || '';\n" +
                "    var msgs = [];\n" +
                "    try {\n" +
                "        var parsed = JSON.parse(raw);\n" +
                "        msgs = Array.isArray(parsed) ? parsed : [parsed];\n" +
                "    } catch (e) {\n" +
                "        response.setStatus(400);\n" +
                "        response.setBody({ status: 'FAILED', message: 'Body is not JSON: ' + e.message });\n" +
                "        return;\n" +
                "    }\n" +
                "    var dispatcher = new sn_acc_shadow_ai.AIGDiscoveryDispatcher();\n" +
                "    var ok = 0, failed = [];\n" +
                "    for (var i = 0; i < msgs.length; i++) {\n" +
                "        try {\n" +
                "            var m = msgs[i];\n" +
                "            if (m && m.payload && typeof m.payload !== 'string') m.payload = JSON.stringify(m.payload);\n" +
                "            dispatcher.dispatch(JSON.stringify(m));\n" +
                "            ok++;\n" +
                "        } catch (e2) {\n" +
                "            gs.error('[AICTIngestBridge] dispatch failed: ' + e2.message);\n" +
                "            failed.push(e2.message);\n" +
                "        }\n" +
                "    }\n" +
                "    gs.info('[AICTIngestBridge] received ' + msgs.length + ' message(s), dispatched ' + ok + ', failed ' + failed.length + ', bytes ' + raw.length);\n" +
                "    response.setStatus(failed.length && !ok ? 500 : 200);\n" +
                "    response.setBody({ status: failed.length ? (ok ? 'PARTIAL' : 'FAILED') : 'SUCCESS', dispatched: ok, errors: failed });\n" +
                "})(request, response);");
            var oid = o.insert();
            var chk = new GlideRecord('sys_ws_operation');
            chk.get(oid);
            say('  CREATED ' + chk.getValue('operation_uri') + ' (definition ' + did + ', scope ' +
                (chk.getValue('sys_scope') === SCOPE ? 'sn_acc_shadow_ai' : 'WRONG: ' + chk.getDisplayValue('sys_scope')) + ')');
        }
    }

    // ------------------------------------------------------------------ 3. application access
    if (OPTIONS.fixAppAccess) {
        say('== Application Access on ACC framework tables');
        var tables = { sn_agent_policy: ['create_access', 'update_access', 'delete_access'],
                       sn_agent_check: ['create_access', 'update_access'],
                       sn_agent_policy_param: ['create_access', 'update_access'],
                       sn_agent_check_def: ['create_access', 'update_access'] };
        for (var t in tables) {
            var so = new GlideRecord('sys_db_object');
            if (!so.get('name', t)) { say('  ' + t + ': table not found'); continue; }
            var off = [];
            for (var i = 0; i < tables[t].length; i++) if (so.getValue(tables[t][i]) != '1') off.push(tables[t][i]);
            if (!off.length) { say('  ' + t + ': OK'); continue; }
            if (DRY_RUN) { say('  ' + t + ': WOULD ENABLE ' + off.join(', ')); continue; }
            for (var k = 0; k < off.length; k++) so.setValue(off[k], true);
            so.update();
            say('  ' + t + ': ENABLED ' + off.join(', '));
        }
    }
}

// ------------------------------------------------------------------ 4. prompt collection
if (OPTIONS.enablePromptCollection) {
    say('== Prompt collection (sn_shadow_ai.prompt_collection.enabled)');
    var p = new GlideRecord('sys_properties');
    if (!p.get('name', 'sn_shadow_ai.prompt_collection.enabled')) say('  property not found (Shadow AI Detection installed?)');
    else if (p.getValue('value') == 'true') say('  already true');
    else if (DRY_RUN) say('  WOULD SET to true');
    else { p.setValue('value', 'true'); p.update(); say('  SET to true'); }
}

// ------------------------------------------------------------------ 5. GlideDigest bug (Brazil builds)
if (OPTIONS.fixGlideDigest) {
    say('== GlideDigest check (AIProxyMonitoredDomainsSerializer)');
    var si = new GlideRecord('sys_script_include');
    si.addQuery('name', 'AIProxyMonitoredDomainsSerializer');
    si.addQuery('sys_scope.scope', 'sn_acc_shadow_ai');
    si.query();
    if (!si.next()) say('  script include not found');
    else {
        var src = si.getValue('script');
        var from = 'new GlideDigest().getSHA256Base64String(content)';
        var to = 'new GlideDigest().getSHA256Base64(content)';
        var hasCall = src.indexOf(from) > -1;
        var methodExists = false;
        try { methodExists = typeof new GlideDigest().getSHA256Base64String === 'function'; } catch (e) { methodExists = false; }
        if (!hasCall) say('  OK (no getSHA256Base64String call)');
        else if (methodExists) say('  OK (call present, and this platform has the method)');
        else if (src.split(from).length - 1 !== 1) say('  call found more than once; not changing it automatically');
        else if (DRY_RUN) say('  WOULD REPLACE getSHA256Base64String -> getSHA256Base64 (method missing on this platform)');
        else { si.setValue('script', src.replace(from, to)); si.update(); say('  REPLACED getSHA256Base64String -> getSHA256Base64 (an app upgrade will undo this)'); }
    }
}

say(DRY_RUN ? '\nDRY RUN: nothing was changed. Set DRY_RUN = false and run again to apply.' : '\nDone.');
gs.print('\n' + REPORT.join('\n'));

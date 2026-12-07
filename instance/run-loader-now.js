/*
 * Run Shadow AI Detection's "Agent Client Collector" loader now instead of waiting for its hourly run.
 * It moves captured conversations (sn_acc_shadow_ai_*) into Shadow AI Detection, which is what
 * AI Control Tower displays. Wait ~30 seconds, then run check-pipeline.js or refresh AI Control Tower.
 * Run in: System Definition > Scripts - Background, scope "global".
 */
var src = new GlideRecord('sn_shadow_ai_source_connection');
src.addQuery('active', true);
src.query();
var found = false;
while (src.next()) { if (src.getDisplayValue('source_type') == 'Agent Client Collector') { found = true; break; } }
if (!found) {
    gs.print('No active "Agent Client Collector" source connection in Shadow AI Detection.');
} else if (src.isValidField('ingestion_mode') && src.getValue('ingestion_mode') == 'push') {
    gs.print('The active ACC source connection is in push (Hermes stream) mode, so there is no loader to run, ' +
             'and traffic delivered by the bridge will not load. See docs/known-issues.md #19.');
} else {
    var job = new GlideRecord('sysauto');
    if (!job.get(src.getValue('scheduled_job'))) {
        gs.print('Source connection has no scheduled job: ' + src.getDisplayValue('scheduled_job'));
    } else {
        var full = new GlideRecord(job.getValue('sys_class_name'));
        full.get(job.getUniqueValue());
        gs.executeNow(full);
        gs.print('Queued "' + job.getValue('name') + '". Results appear in ~30 seconds ' +
                 '(System Log: source sn_shadow_ai, message "AccDataLoader: run complete").');
    }
}

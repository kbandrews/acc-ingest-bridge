/*
 * Remove the ingest bridge REST endpoint (for example once ServiceNow provisions hermes-internal and
 * the "ACC Shadow AI Inbound Stream" can be activated). Leaves Application Access, prompt collection
 * and captured data as they are.
 * Run in: System Definition > Scripts - Background, scope "global". Set DRY_RUN = false to apply.
 */
var DRY_RUN = true;
var d = new GlideRecord('sys_ws_definition');
d.addQuery('service_id', 'aict_ingest_bridge');
d.addQuery('namespace', 'sn_acc_shadow_ai');
d.query();
if (!d.next()) {
    gs.print('Ingest bridge endpoint not found; nothing to remove.');
} else {
    var o = new GlideRecord('sys_ws_operation');
    o.addQuery('web_service_definition', d.getUniqueValue());
    o.query();
    gs.print((DRY_RUN ? 'WOULD DELETE' : 'DELETING') + ' definition ' + d.getUniqueValue() + ' and ' + o.getRowCount() + ' operation(s)');
    if (!DRY_RUN) {
        while (o.next()) o.deleteRecord();
        d.deleteRecord();
        gs.print('Removed /api/sn_acc_shadow_ai/aict_ingest_bridge. Run "sudo ./accb uninstall" on laptops that used it.');
    }
}

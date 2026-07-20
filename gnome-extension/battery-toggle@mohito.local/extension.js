import Gio from 'gi://Gio';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const SERVICE_NAME = 'battery-check.service';

function runCommand(argv, onDone) {
    try {
        const proc = new Gio.Subprocess({
            argv,
            flags: Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE,
        });
        proc.init(null);
        proc.communicate_utf8_async(null, null, (p, res) => {
            try {
                const [, stdout] = p.communicate_utf8_finish(res);
                if (onDone)
                    onDone(p.get_exit_status(), stdout ? stdout.trim() : '');
            } catch (e) {
                logError(e, 'battery-toggle command callback failed');
            }
        });
    } catch (e) {
        logError(e, 'battery-toggle failed to spawn command');
    }
}

export default class BatteryToggleExtension extends Extension {
    enable() {
        runCommand(['systemctl', '--user', 'start', SERVICE_NAME], (exitStatus) => {
            if (exitStatus === 0)
                Main.notify('Battery Check', 'Monitoring turned on');
            else
                Main.notify('Battery Check', 'Failed to start service — check journalctl --user -u ' + SERVICE_NAME);
        });
    }

    disable() {
        runCommand(['systemctl', '--user', 'stop', SERVICE_NAME], (exitStatus) => {
            if (exitStatus === 0)
                Main.notify('Battery Check', 'Monitoring turned off');
        });
    }
}

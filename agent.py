#!/usr/bin/env python3
import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib
import sys

BUS_NAME = 'org.bluez'
AGENT_PATH = '/org/bluez/agent/speaker'

def log(msg):
    print(f"[agent] {msg}", flush=True)

class SpeakerAgent(dbus.service.Object):
    @dbus.service.method('org.bluez.Agent1', in_signature='', out_signature='')
    def Release(self):
        log("Release")

    @dbus.service.method('org.bluez.Agent1', in_signature='o', out_signature='s')
    def RequestPinCode(self, device):
        log(f"RequestPinCode {device}")
        return '0000'

    @dbus.service.method('org.bluez.Agent1', in_signature='o', out_signature='u')
    def RequestPasskey(self, device):
        log(f"RequestPasskey {device}")
        return 0

    @dbus.service.method('org.bluez.Agent1', in_signature='ou', out_signature='')
    def DisplayPasskey(self, device, passkey):
        log(f"DisplayPasskey {device} {passkey}")

    @dbus.service.method('org.bluez.Agent1', in_signature='os', out_signature='')
    def DisplayPinCode(self, device, pincode):
        log(f"DisplayPinCode {device} {pincode}")

    @dbus.service.method('org.bluez.Agent1', in_signature='ou', out_signature='')
    def RequestConfirmation(self, device, passkey):
        log(f"RequestConfirmation {device} {passkey} → accepted")

    @dbus.service.method('org.bluez.Agent1', in_signature='o', out_signature='')
    def AuthorizeService(self, device):
        log(f"AuthorizeService {device}")

    @dbus.service.method('org.bluez.Agent1', in_signature='', out_signature='')
    def Cancel(self):
        log("Cancel")

def main():
    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    bus = dbus.SystemBus()

    try:
        obj = bus.get_object(BUS_NAME, '/org/bluez')
        manager = dbus.Interface(obj, 'org.bluez.AgentManager1')
    except dbus.DBusException as e:
        log(f"Failed to connect to BlueZ: {e}")
        sys.exit(1)

    agent = SpeakerAgent(bus, AGENT_PATH)

    caps = ('DisplayYesNo', 'NoInputNoOutput')
    registered = False
    for cap in caps:
        try:
            manager.RegisterAgent(AGENT_PATH, cap)
            manager.RequestDefaultAgent(AGENT_PATH)
            log(f"Registered ({cap})")
            registered = True
            break
        except dbus.DBusException as e:
            log(f"Failed to register with {cap}: {e}")

    if not registered:
        log("Could not register agent with any capability")
        sys.exit(1)

    try:
        GLib.MainLoop().run()
    except KeyboardInterrupt:
        pass

if __name__ == '__main__':
    main()

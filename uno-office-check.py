import pathlib
import sys
import time
import zipfile

import uno
from com.sun.star.beans import PropertyValue


def wait_until(predicate, description, timeout=25):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        try:
            result = predicate()
        except Exception:
            result = None
        if result:
            return result
        time.sleep(0.3)
    raise RuntimeError(description)


port, marker_path, workspace, action = sys.argv[1:]
marker = pathlib.Path(marker_path)
base = pathlib.Path(workspace)
context = uno.getComponentContext()
resolver = context.ServiceManager.createInstanceWithContext(
    "com.sun.star.bridge.UnoUrlResolver", context
)
remote = wait_until(
    lambda: resolver.resolve(
        f"uno:socket,host=127.0.0.1,port={port};urp;StarOffice.ComponentContext"
    ),
    "Office UNO listener was unavailable",
)
services = remote.ServiceManager
desktop = services.createInstanceWithContext("com.sun.star.frame.Desktop", remote)

doc = wait_until(
    lambda: desktop.getCurrentComponent(),
    "Office opened without a current document",
)
assert doc.supportsService("com.sun.star.text.TextDocument"), "Writer did not open"
frame = doc.getCurrentController().getFrame()
doc.Text.String = "Office can edit and save this local document without launching Desktop."
document_path = base / "local-edit.odt"
doc.storeAsURL(uno.systemPathToFileUrl(str(document_path)), ())
with zipfile.ZipFile(document_path) as saved:
    assert b"Office can edit and save this local document" in saved.read("content.xml")
assert not marker.exists(), "Opening Office or saving a local file launched Desktop"
print("PASS: Writer starts, edits and saves locally without launching Desktop", flush=True)

if action != "-":
    configuration = services.createInstanceWithContext(
        "com.sun.star.configuration.ConfigurationProvider", remote
    )
    add_on_path = PropertyValue()
    add_on_path.Name = "nodepath"
    add_on_path.Value = "/org.openoffice.Office.Addons/AddonUI/AddonMenu"
    menu = configuration.createInstanceWithArguments(
        "com.sun.star.configuration.ConfigurationAccess", (add_on_path,)
    )
    matching_items = [
        menu.getByName(name) for name in menu.getElementNames()
        if menu.getByName(name).URL == action
    ]
    assert len(matching_items) == 1, "Office did not register exactly one Sign in menu entry"
    print("PASS: the Sign in menu entry is registered", flush=True)
    transformer = services.createInstanceWithContext("com.sun.star.util.URLTransformer", remote)
    address = uno.createUnoStruct("com.sun.star.util.URL")
    address.Complete = action
    _, parsed_address = transformer.parseStrict(address)
    dispatch = frame.queryDispatch(parsed_address, "_self", 0)
    assert dispatch, "Sign in dispatch is unavailable"
    dispatch.dispatch(parsed_address, ())
    launched = wait_until(
        lambda: marker.exists() and marker.read_text().strip(),
        "Explicit sign-in dispatch did not open the Desktop test stub",
    )
    assert len(launched.splitlines()) == 1, "Desktop opened more than once for one request"
    print("PASS: explicit Sign in opens Desktop once", flush=True)

desktop.terminate()


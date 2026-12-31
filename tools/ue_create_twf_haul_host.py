"""Create the cooked 2x1 Haul weapon-inventory host from the validated Ray host.

Run through UnrealEditor-Cmd -run=pythonscript. Only plugin content is changed.
"""
import unreal


PLUGIN = "/TWFWeaponInventory"
RAY_NAME = "BP_TWFWeaponInventoryHost_Ray"
HAUL_NAME = "BP_TWFWeaponInventoryHost_Haul"
SAVE_EVENT_FUNCTION = "TWFOnAnySaveStarted"


def ensure_empty_save_callback(bp):
    if unreal.BlueprintEditorLibrary.find_graph(bp, SAVE_EVENT_FUNCTION) is None:
        graph = unreal.BlueprintEditorLibrary.add_function_graph(bp, SAVE_EVENT_FUNCTION)
        if graph is None:
            raise RuntimeError("could not add " + SAVE_EVENT_FUNCTION)
        unreal.log_warning("[TWF-HAUL] added empty UFunction {}".format(SAVE_EVENT_FUNCTION))
    unreal.BlueprintEditorLibrary.compile_blueprint(bp)

asset_tools = unreal.AssetToolsHelpers.get_asset_tools()
haul = unreal.load_asset(f"{PLUGIN}/{HAUL_NAME}")
if haul is None:
    ray = unreal.load_asset(f"{PLUGIN}/{RAY_NAME}")
    if ray is None:
        raise RuntimeError("Ray template asset could not be loaded")
    haul = asset_tools.duplicate_asset(HAUL_NAME, PLUGIN, ray)
    if haul is None:
        raise RuntimeError("duplicate_asset returned None")

haul.modify()
unreal.BlueprintEditorLibrary.compile_blueprint(haul)
ensure_empty_save_callback(haul)
ray = unreal.load_asset(f"{PLUGIN}/{RAY_NAME}")
if ray is None:
    raise RuntimeError("Ray template asset could not be loaded")
ray.modify()
ensure_empty_save_callback(ray)

generated_class = unreal.load_class(None, f"{PLUGIN}/{HAUL_NAME}.{HAUL_NAME}_C")
if generated_class is None:
    raise RuntimeError("Haul generated class did not compile")
cdo = unreal.get_default_object(generated_class)
inventory = cdo.get_editor_property("Inventory")
inventory.modify()
inventory.set_editor_property("MaxItems", 2)
inventory.set_editor_property("Columns", 2)
inventory.set_editor_property("bDisplayAsSorted", False)

unreal.BlueprintEditorLibrary.compile_blueprint(haul)
unreal.EditorAssetLibrary.save_loaded_asset(haul, only_if_is_dirty=False)
unreal.EditorAssetLibrary.save_loaded_asset(ray, only_if_is_dirty=False)
unreal.log_warning("[TWF-HAUL] saved {} MaxItems={} Columns={} sorted={}".format(
    haul.get_path_name(), inventory.get_editor_property("MaxItems"),
    inventory.get_editor_property("Columns"), inventory.get_editor_property("bDisplayAsSorted")))

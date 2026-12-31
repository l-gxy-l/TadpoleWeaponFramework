import unreal


def describe(label, obj):
    unreal.log_warning("[TWF-INSPECT] {} type={} class={}".format(label, type(obj), obj.get_class().get_path_name() if obj else None))
    for prop in ("MaxItems", "Columns", "bDisplayAsSorted", "bIsCommunal"):
        try:
            unreal.log_warning("[TWF-INSPECT] {}.{}={}".format(label, prop, obj.get_editor_property(prop)))
        except Exception as exc:
            unreal.log_warning("[TWF-INSPECT] {}.{} unavailable: {}".format(label, prop, exc))


for asset_name in ("BP_TWFWeaponInventoryHost_Ray", "BP_TWFWeaponInventoryHost_Haul"):
    bp = unreal.load_asset(f"/TWFWeaponInventory/{asset_name}")
    unreal.log_warning("[TWF-INSPECT] bp={} class={}".format(bp, bp.get_class().get_path_name()))
    generated_class = unreal.load_class(None, f"/TWFWeaponInventory/{asset_name}.{asset_name}_C")
    unreal.log_warning("[TWF-INSPECT] generated_class={}".format(generated_class))
    cdo = unreal.get_default_object(generated_class)
    unreal.log_warning("[TWF-INSPECT] {} save_callback={} cdo_attrs={}".format(
        asset_name,
        hasattr(cdo, "TWFOnAnySaveStarted"),
        [x for x in dir(cdo) if "TWF" in x or "save" in x.lower()]))
    graph = unreal.BlueprintEditorLibrary.find_graph(bp, "TWFOnAnySaveStarted")
    class_attrs = [x for x in dir(generated_class) if "TWF" in x or "save" in x.lower()]
    cdo_new = generated_class.get_default_object() if hasattr(generated_class, "get_default_object") else None
    cdo_new_attrs = [x for x in dir(cdo_new) if "TWF" in x or "save" in x.lower()] if cdo_new else []
    unreal.log_warning("[TWF-INSPECT] {} graph={} class_attrs={} cdo_new_attrs={}".format(asset_name, graph, class_attrs, cdo_new_attrs))
    for name in ("Inventory", "InventoryInteraction", "SaveComponent"):
        try:
            describe(name, cdo.get_editor_property(name))
        except Exception as exc:
            unreal.log_warning("[TWF-INSPECT] CDO {} unavailable: {}".format(name, exc))

bp = unreal.load_asset("/TWFWeaponInventory/BP_TWFWeaponInventoryHost_Ray")

subsystem = unreal.get_engine_subsystem(unreal.SubobjectDataSubsystem)
unreal.log_warning("[TWF-INSPECT] SubobjectDataSubsystem methods: {}".format([x for x in dir(subsystem) if not x.startswith("_")]))
try:
    handles = subsystem.k2_gather_subobject_data_for_blueprint(bp)
    unreal.log_warning("[TWF-INSPECT] handles={}".format(handles))
    for handle in handles:
        data = subsystem.k2_find_subobject_data_from_handle(handle)
        unreal.log_warning("[TWF-INSPECT] handle={} data={} object={} name={} display={}".format(
            handle, data, data.get_object() if hasattr(data, "get_object") else None,
            data.get_object().get_name() if hasattr(data, "get_object") else None,
            data.get_display_name() if hasattr(data, "get_display_name") else None))
except Exception as exc:
    unreal.log_warning("[TWF-INSPECT] gather failed: {}".format(exc))

unreal.log_warning("[TWF-INSPECT] BlueprintEditorLibrary methods: {}".format([x for x in dir(unreal.BlueprintEditorLibrary) if not x.startswith("_")]))
unreal.log_warning("[TWF-INSPECT] AssetTools methods: {}".format([x for x in dir(unreal.AssetToolsHelpers.get_asset_tools()) if not x.startswith("_")]))

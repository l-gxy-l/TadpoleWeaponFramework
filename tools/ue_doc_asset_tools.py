import unreal

unreal.log_warning("[TWF-DOC] duplicate_asset doc: {}".format(unreal.AssetTools.duplicate_asset.__doc__))
unreal.log_warning("[TWF-DOC] duplicate_asset dir: {}".format([x for x in dir(unreal.AssetTools.duplicate_asset) if not x.startswith("_")]))

extends Node3D
# Placeholder until the editor lands: shows the demo stage.

func _ready() -> void:
	add_child(Stage.new())
	var cam := OrbitCamera.new()
	add_child(cam)
	cam.reset_view(true)

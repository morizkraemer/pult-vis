# Pult Vis bug list

Add new finds here. Tests: `tools/test_rig.gd`, `tools/test_dmx_input.gd` (headless),
`tools/test_editor.gd` (needs a display: `xvfb-run -a -s "-screen 0 1600x1000x24" godot --path . --resolution 1600x1000 --script res://tools/test_editor.gd`).

## Fixed (bug hunt 10 Dec 2026, branch claude/bugs)

1. **Second beam below the floor** (Moriz: "a beam from the top and the bottom"). It was each spotlight's specular highlight on the glossy floor: Godot lights are points, so with roughness 0.2 the lamp's reflection stretches into a long streak under the lamp. It is not SSR (it stays with SSR off and goes away with specular 0). Spot `light_specular` 0.6 -> 0.1. Check with `tools/floor_shot.gd`.
2. **Dragging in Perspective moved the floor.** In the default show nearly every click hits the floor plane or the haze box, so a left-drag selected and dragged the floor, and orbit only worked on the sky. A drag that starts on an unselected plane or haze box now orbits (Perspective) or box-selects (ortho). A click still selects it.
3. **Array pop-up undid the wrong edit.** If you pressed Ctrl+Z (or made any edit) while the pop-up was open, the next preview rebuild undid your earlier edit. It now only undoes its own preview.
4. **Edits in Live mode.** Delete, Cmd+D, Cmd+A and the tool keys acted invisibly behind the live view. They are now blocked in Live; Esc leaves Live.
5. **Edit/Live switches** showed the wrong mode after toggling with L or Esc.
6. **Closing lost unsaved work silently.** Closing now asks Save / Don't save / Cancel. The window title shows the file name, with "•" when there are unsaved changes.
7. **Failed saves said nothing.** They now show a toast with the error.
8. **.pultvis: missing GDTF.** A fixture whose GDTF was missing at save time pointed at `gdtf/<name>` in the show, which was never packed. Its original path is now kept.
9. **.pultvis: same file name.** Two different GDTFs with the same file name (bundled and Pult library) overwrote each other in the zip. The second is now packed as `name (2).gdtf`.
10. **Empty undo steps.** Number fields re-applied on focus loss and created undo steps with no change. `Rig.update` now skips no-op changes, and fields apply once and release focus on Enter.
11. **Undo during a gizmo drag.** Ctrl+Z mid-drag broke the drag's undo batch. Undo/redo are now ignored while an edit batch is open.
12. **Alt-drag copy took two undo steps** (the copy, then the move). It is now one.
13. **Scaling rotated objects.** On a box turned 90° about Y, the X handle grew the wrong side. Scaling now grows the local side that lines up with the dragged world axis.
14. **Name field** only committed on Enter. It now also commits on focus loss. Number fields revert text that isn't a number.
15. **Patch sheet** rebuilt (cleared) its Tree inside the Tree's own `item_edited` signal. The edit is now applied deferred.
16. **GDTF geometry references** drew their model twice (on the reference and on the template copy).
17. **Full universe.** New fixtures and copies landed on address 1 of a full universe, overlapping (only flagged red). They now roll over to the next universe with room.
18. **Missing-GDTF fixtures** (red box) showed no selection highlight.
19. **Library:** a GDTF with no modes crashed the + Add pop-over.
20. **Toasts:** an older toast's timer hid a newer toast early.
21. **Not remembered between runs:** quality, view layout and the haze slider. They are now kept in the app settings.

## Checked, no bug

- Picking fixtures inside the haze box: works in all 4 views (scripted clicks). In Side view the default row of fixtures covers itself.
- 16-bit pan/tilt (coarse+fine, incl. the MH368ZW's fine on channel 13), strobe (Shutter1Strobe flashes), colour wheel slot colour reaching the light.
- Every GDTF in fixtures/ and /tmp/gdtf (MH1, MH368ZW, Cameo, Remus, Alpha Beam 700, Ultra Hex Bar 12): loads, every mode builds a beam, full DMX applies without engine errors.
- Startup log: no warnings except the Remus in patch.json (see open 1).
- Occlusion rows: past 512 beams, new beams just lose beam shadows (no crash).
- MH368ZW Shutter 255 is "Strobe slow to fast" and 0 is "No strobe": the vis is right. Test tools now pick the first non-closed Shutter1 function as "open".

## Open

1. The default `patch.json` lists a Remus whose GDTF (GDTF Share, can't be committed) is only on Moriz's Mac. On other machines and in standalone builds it is skipped with a warning.
2. The haze slider and quality are app settings, not part of the .pultvis show.
3. Live mode end to end over the network (send_test.py -> editor) was not run in the bug hunt: parallel workers held UDP 6454/5568. Covered instead by test_dmx_input (25/25) and DMX injection in test_editor.
4. GeometryReference templates: channels that target a *child* of the template (not the template itself) are shared by every instance.
5. Box select uses each item's pivot, not its bounds.
6. Scaling an object rotated by a non-right angle grows the nearest local side.
7. The rig list and patch sheet rebuild on every change, including each frame of a drag. Fine at tens of fixtures; may get slow at hundreds.
8. test_editor deletes `user://settings.json` (shared with a locally running Pult Vis).
9. Known unsupported: multi DMX breaks, prism/frost, gobo rotation, 3ds models.

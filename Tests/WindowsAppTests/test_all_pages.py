"""Synthetic checks of "apply new work to all pages" and "remove from all pages".

They mirror the Mac 0.9.13 (35) PageWorkspaceTests cases. Only generated white
images are used; these are not Windows OS/user acceptance.
"""
import os
os.environ.setdefault('QT_QPA_PLATFORM', 'offscreen')
from copy import deepcopy
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

from PySide6.QtGui import QColor, QImage
from PySide6.QtWidgets import QApplication, QMessageBox

from platforms.windows.bluraction.editor import Workspace
from platforms.windows.bluraction.ui import BlurActionWindow

APP = QApplication.instance() or QApplication([])
if not isinstance(APP, QApplication):
    raise RuntimeError('Run this suite in its own process.')


def white_image(path):
    image = QImage(160, 100, QImage.Format.Format_RGBA8888)
    image.fill(QColor('white'))
    if not image.save(str(path)):
        raise RuntimeError('Synthetic image was not written')


def shapes(page):
    return [next(iter(region['shape'].values())) for region in page.state['regions']]


def rects(page):
    return [(shape['origin'], shape['size']) for shape in shapes(page)]


def ids(page):
    return [shape['id'] for shape in shapes(page)] + [drawing['id'] for drawing in page.state['drawings']]


def cover(workspace, x):
    """Each cover sits at its own place: equal covers would be skipped as already there."""
    return workspace.add_cover('rectangle', [[x, .1], [x + .1, .2]])


class AllPagesEngineTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.source = Path(self.temp.name) / 'synthetic.png'
        white_image(self.source)

    def workspace(self, pages):
        workspace = Workspace()
        workspace.load([self.source] * pages)
        return workspace

    def undo_counts(self, workspace):
        return [len(workspace._undo.get(index, [])) for index in range(len(workspace.pages))]

    def test_applying_to_all_pages_sends_only_new_layers_and_keeps_manual_page_edits(self):
        workspace = self.workspace(3)
        first = cover(workspace, .1)
        self.assertEqual(workspace.distribute_layers(), (1, 2))
        first_rect = rects(workspace.pages[0])[0]
        self.assertEqual([rects(page) for page in workspace.pages], [[first_rect]] * 3)
        # A copy keeps its layer's id: the same id on several pages is one layer and its copies.
        self.assertEqual([ids(page) for page in workspace.pages], [[first]] * 3)

        # Manual work on the other pages: page 2 moves its copy, page 3 deletes it.
        workspace.set_page(1)
        workspace.selectionID = ids(workspace.page)[0]
        workspace.move_selected(.5, .5)
        moved = rects(workspace.page)[0]
        self.assertNotEqual(moved, first_rect)
        workspace.set_page(2)
        workspace.selectionID = ids(workspace.page)[0]
        workspace.delete_selected()
        workspace.set_page(0)

        # Nothing new yet: a second run changes no page and adds no undo step.
        before = (deepcopy([page.state for page in workspace.pages]), self.undo_counts(workspace))
        self.assertEqual(workspace.distribute_layers(), (0, 0))
        self.assertIsNone(workspace.layers_for_all_pages())
        self.assertEqual((deepcopy([page.state for page in workspace.pages]), self.undo_counts(workspace)), before)

        # Two new covers: both travel although only the last one drawn is selected.
        second, third = cover(workspace, .3), cover(workspace, .5)
        self.assertEqual(workspace.selection_ids, {third})
        self.assertEqual(workspace.layers_for_all_pages(), ({second, third}, False))
        self.assertEqual(workspace.distribute_layers(), (2, 2))
        new_rects = rects(workspace.pages[0])[1:]
        self.assertEqual(ids(workspace.pages[0]), [first, second, third])
        self.assertEqual(rects(workspace.pages[1]), [moved] + new_rects)
        self.assertEqual(rects(workspace.pages[2]), new_rects)
        self.assertEqual(rects_of(workspace._undo[1][-1]), [moved])
        self.assertEqual(workspace._redo[1], [])
        workspace.set_page(1)
        workspace.undo()
        self.assertEqual(rects(workspace.page), [moved])
        workspace.redo()
        self.assertEqual(rects(workspace.page), [moved] + new_rects)

        # A copy on another page counts as sent, so applying from that page resends nothing.
        workspace.set_page(2)
        self.assertEqual(workspace.distribute_layers(), (0, 0))
        # Choosing a sent layer sends it again on request: the page that still holds its
        # (moved) copy is skipped, the page that deleted it gets it back.
        workspace.set_page(0)
        workspace.selectionID = first
        self.assertEqual(workspace.layers_for_all_pages(), ({first}, True))
        self.assertEqual(workspace.distribute_layers({first}), (1, 1))
        self.assertEqual(rects(workspace.pages[1]), [moved] + new_rects)
        self.assertEqual(len(rects(workspace.pages[2])), 3)
        counts = self.undo_counts(workspace)
        self.assertEqual(workspace.distribute_layers({first}), (1, 0))
        self.assertEqual(self.undo_counts(workspace), counts)

        # Drawings (shapes, arrows, text) follow the same rule as covers.
        workspace.add_drawing('arrow', [[.1, .1], [.4, .4]])
        self.assertEqual(workspace.distribute_layers(), (1, 2))
        workspace.set_page(1)
        own = workspace.add_drawing('line', [[.2, .8], [.9, .8]])
        workspace.set_page(0)
        workspace.add_drawing('rectangle', [[.5, .5], [.7, .7]])
        self.assertEqual(workspace.distribute_layers(), (1, 2))
        self.assertEqual([d['kind'] for d in workspace.pages[1].state['drawings']], ['arrow', 'line', 'rectangle'])
        self.assertEqual(workspace.pages[1].state['drawings'][1]['id'], own)
        self.assertEqual([d['kind'] for d in workspace.pages[2].state['drawings']], ['arrow', 'rectangle'])
        self.assertEqual([len(rects(page)) for page in workspace.pages], [3, 3, 3])

    def test_copies_keep_their_ids_and_groups_stay_groups_with_a_new_id_per_page(self):
        workspace = self.workspace(3)
        one, two = cover(workspace, .1), cover(workspace, .3)
        arrow = workspace.add_drawing('arrow', [[.1, .5], [.4, .6]])
        workspace.group_selected({one, arrow})
        self.assertEqual(workspace.distribute_layers(), (3, 2))
        self.assertEqual([ids(page) for page in workspace.pages], [[one, two, arrow]] * 3)
        groups = []
        for page in workspace.pages:
            region_groups = [region['effect'].get('groupID') for region in page.state['regions']]
            self.assertIsNotNone(region_groups[0])
            self.assertIsNone(region_groups[1])
            self.assertEqual(page.state['drawings'][0].get('groupID'), region_groups[0])
            groups.append(region_groups[0])
        self.assertEqual(len(set(groups)), 3)

        # With nothing new, selecting one member resends its whole group.
        workspace.set_page(1)
        workspace.selection_ids = set(ids(workspace.page))
        workspace.delete_selected()
        workspace.set_page(0)
        workspace.selectionID = arrow
        self.assertEqual(workspace.layers_for_all_pages(), ({one, arrow}, True))
        self.assertEqual(workspace.distribute_layers({one, arrow}), (2, 1))
        self.assertEqual(len(ids(workspace.pages[1])), 2)

    def test_removing_from_all_pages_takes_the_layer_and_its_copies_and_keeps_other_work(self):
        workspace = self.workspace(4)
        first, second = cover(workspace, .1), cover(workspace, .3)
        arrow = workspace.add_drawing('arrow', [[.1, .5], [.4, .6]])
        self.assertEqual(workspace.distribute_layers(), (3, 3))
        second_rect = rects(workspace.pages[0])[1]

        # Page 2 moves its copy of the first cover and adds its own; page 3 removed the copy.
        workspace.set_page(1)
        workspace.selectionID = ids(workspace.page)[0]
        workspace.move_selected(.5, .5)
        cover(workspace, .8)
        own_rect = rects(workspace.page)[2]
        workspace.set_page(2)
        workspace.selectionID = ids(workspace.page)[0]
        workspace.delete_selected()
        workspace.set_page(0)
        undo_before = self.undo_counts(workspace)

        # Nothing selected: nothing is removed.
        self.assertEqual(workspace.layers_everywhere(), (0, 0))
        self.assertEqual(workspace.remove_layers_everywhere(), (0, 0))
        self.assertEqual(self.undo_counts(workspace), undo_before)

        workspace.selection_ids = {first, arrow}
        self.assertEqual(workspace.layers_everywhere(), (7, 4))
        self.assertEqual(len(rects(workspace.pages[0])), 2)
        self.assertEqual(workspace.remove_layers_everywhere(), (7, 4))
        self.assertEqual(workspace.selection_ids, set())
        self.assertEqual(ids(workspace.pages[0]), [second])
        self.assertEqual(rects(workspace.pages[1]), [second_rect, own_rect])
        self.assertEqual(rects(workspace.pages[2]), [second_rect])
        self.assertEqual(rects(workspace.pages[3]), [second_rect])
        self.assertEqual([len(page.state['drawings']) for page in workspace.pages], [0, 0, 0, 0])
        self.assertEqual(self.undo_counts(workspace), [count + 1 for count in undo_before])
        self.assertEqual(len(workspace._undo[1][-1]['regions']), 3)

        # Each page restores its own removal.
        workspace.undo()
        self.assertEqual(ids(workspace.page), [first, second, arrow])
        workspace.redo()
        self.assertEqual(ids(workspace.page), [second])

        # Starting from a copy reaches the original and the other copies too.
        workspace.set_page(3)
        copy_id = ids(workspace.page)[0]
        self.assertEqual(workspace.remove_layers_everywhere({copy_id}), (4, 4))
        self.assertEqual(rects(workspace.pages[1]), [own_rect])
        self.assertEqual(workspace.remove_layers_everywhere({copy_id}), (0, 0))

    def test_resending_from_a_copy_and_removing_from_any_page_reach_every_copy(self):
        workspace = self.workspace(3)
        first = cover(workspace, .1)
        workspace.distribute_layers()
        workspace.set_page(2)
        workspace.selectionID = first
        workspace.delete_selected()
        # Page 2 resends its copy: only page 3, which no longer holds it, gains one.
        workspace.set_page(1)
        self.assertEqual(workspace.distribute_layers({first}), (1, 1))
        self.assertEqual([ids(page) for page in workspace.pages], [[first]] * 3)
        workspace.set_page(2)
        self.assertEqual(workspace.remove_layers_everywhere({first}), (3, 3))
        self.assertEqual([ids(page) for page in workspace.pages], [[], [], []])

    def test_copies_share_their_layers_id_so_a_saved_project_keeps_the_link(self):
        workspace = self.workspace(3)
        first = cover(workspace, .1)
        arrow = workspace.add_drawing('arrow', [[.1, .5], [.4, .6]])
        workspace.distribute_layers()
        self.assertEqual([ids(page) for page in workspace.pages], [[first, arrow]] * 3)
        # Page 2 moves its copy; page 3 removes its copy of the cover.
        workspace.set_page(1)
        workspace.selectionID = first
        workspace.move_selected(.5, .5)
        moved = rects(workspace.page)[0]
        workspace.set_page(2)
        workspace.selectionID = first
        workspace.delete_selected()
        workspace.set_page(0)

        # Save and open again: no session memory is left, and the file format still loads.
        project = Path(self.temp.name) / 'linked.bluraction'
        workspace.save_project(project)
        reopened = Workspace()
        reopened.load_project(project)
        reopened.set_page(0)
        self.assertEqual(reopened._sent_ids, set())
        self.assertEqual(rects(reopened.pages[1]), [moved])
        # What other pages still hold counts as sent; only new work travels.
        self.assertEqual(reopened.unsent_ids(), set())
        self.assertIsNone(reopened.layers_for_all_pages())
        second = cover(reopened, .3)
        self.assertEqual(reopened.unsent_ids(), {second})
        self.assertEqual(reopened.distribute_layers(), (1, 2))
        self.assertEqual(shapes(reopened.pages[2])[0]['id'], second)
        self.assertEqual(rects(reopened.pages[1])[0], moved)
        # Sending the first cover again reaches only the page that removed it.
        self.assertEqual(reopened.distribute_layers({first}), (1, 1))
        self.assertEqual([len(rects(page)) for page in reopened.pages], [2, 2, 2])
        self.assertEqual(rects(reopened.pages[1])[0], moved)

        # A cover this session added to one page only is still new for "all pages".
        third = cover(reopened, .5)
        reopened.pages[2].state['regions'].append(deepcopy(reopened.page.state['regions'][-1]))
        self.assertEqual(reopened.unsent_ids(), {third})
        self.assertEqual(reopened.distribute_layers(), (1, 1))
        self.assertEqual([[shape['id'] for shape in shapes(page)].count(third) for page in reopened.pages], [1, 1, 1])
        self.assertEqual(reopened.remove_layers_everywhere({third}), (3, 3))

        # A layer whose copies share its id is matched by id only: an equal cover with
        # another id that was in the file too stays.
        twin = deepcopy(reopened.pages[0].state['regions'][0])
        twin['shape']['rectangle']['id'] = 'A0000000-0000-4000-8000-000000000001'
        reopened.pages[2].state['regions'].append(twin)
        reopened._reopened_ids.add(twin['shape']['rectangle']['id'])
        # Removing reaches the moved copy by id, and leaves the other layers.
        self.assertEqual(reopened.layers_everywhere({first}), (3, 3))
        self.assertEqual(reopened.remove_layers_everywhere({first}), (3, 3))
        self.assertEqual([[shape['id'] for shape in shapes(page)] for page in reopened.pages],
                         [[second], [second], [second, twin['shape']['rectangle']['id']]])
        self.assertEqual([len(page.state['drawings']) for page in reopened.pages], [1, 1, 1])

    def test_a_reopened_layer_partly_spread_counts_as_sent_but_one_added_now_does_not(self):
        workspace = self.workspace(3)
        first = cover(workspace, .1)
        workspace.pages[1].state['regions'].append(deepcopy(workspace.page.state['regions'][0]))
        # This session put the cover on one other page only: "all pages" still sends it.
        self.assertEqual(workspace.unsent_ids(), {first})
        project = Path(self.temp.name) / 'partly.bluraction'
        workspace.save_project(project)
        reopened = Workspace()
        reopened.load_project(project)
        reopened.set_page(0)
        # The file cannot tell "some pages" from "all pages": held elsewhere means sent.
        self.assertEqual(reopened.unsent_ids(), set())
        self.assertEqual(reopened.distribute_layers(), (0, 0))
        self.assertEqual(workspace.distribute_layers(), (1, 1))
        self.assertEqual([ids(page) for page in workspace.pages], [[first]] * 3)
        self.assertEqual(self.undo_counts(workspace), [1, 0, 1])

    def test_equal_layers_made_separately_stay_but_a_reopened_project_matches_by_shape(self):
        # Layers made in this session are matched by copy link only.
        separate = self.workspace(2)
        first = cover(separate, .1)
        separate.set_page(1)
        cover(separate, .1)
        cover(separate, .8)
        self.assertEqual(rects(separate.pages[1])[0], rects(separate.pages[0])[0])
        separate.set_page(0)
        self.assertEqual(separate.remove_layers_everywhere({first}), (1, 1))
        self.assertEqual(len(rects(separate.pages[1])), 2)
        self.assertEqual(len(separate._undo.get(1, [])), 2)

        # A reopened project has no copy links; its equal layers are found, also after the
        # shown page's coordinates moved by a rounding step.
        saved = self.workspace(2)
        cover(saved, .1)
        saved.set_page(1)
        cover(saved, .1)
        cover(saved, .8)
        project = Path(self.temp.name) / 'pages.bluraction'
        saved.save_project(project)
        before = project.read_bytes()
        reopened = Workspace()
        reopened.load_project(project)
        reopened.set_page(0)
        first = ids(reopened.page)[0]
        nudged = shapes(reopened.pages[1])[0]
        nudged['origin'] = [nudged['origin'][0] + 1e-12, nudged['origin'][1]]
        nudged['size'] = [nudged['size'][0], nudged['size'][1] - 1e-12]
        own_rect = rects(reopened.pages[1])[1]
        self.assertEqual(reopened.distribute_layers(), (1, 0))
        self.assertEqual(reopened._undo.get(1, []), [])
        # A cover made now at the same place is not a copy and was not in the file: it stays.
        reopened.set_page(1)
        made_now = cover(reopened, .1)
        reopened.set_page(0)
        self.assertEqual(reopened.remove_layers_everywhere({first}), (2, 2))
        self.assertEqual(rects(reopened.pages[1])[0], own_rect)
        self.assertEqual(ids(reopened.pages[1])[1], made_now)
        self.assertEqual(project.read_bytes(), before)

    def test_memory_survives_the_page_turn_clone_and_ends_with_the_document(self):
        workspace = self.workspace(2)
        first = cover(workspace, .1)
        workspace.distribute_layers()
        clone = workspace.clone_for_io()
        self.assertEqual(clone._sent_ids, {first})
        self.assertFalse(hasattr(workspace, '_copy_origins'))
        self.assertIsNot(clone._sent_ids, workspace._sent_ids)

        # The ids that came from a project file survive the clone too, and a newly opened
        # document starts with no memory.
        project = Path(self.temp.name) / 'memory.bluraction'
        workspace.save_project(project)
        reopened = Workspace()
        reopened.load_project(project)
        self.assertEqual(reopened._reopened_ids, set(sum((ids(page) for page in reopened.pages), [])))
        self.assertEqual(reopened._reopened_ids, {first})
        self.assertEqual(reopened._sent_ids, set())
        self.assertEqual(reopened.clone_for_io()._reopened_ids, reopened._reopened_ids)
        reopened.load([self.source, self.source])
        self.assertEqual((reopened._sent_ids, reopened._reopened_ids), (set(), set()))
        workspace.load([self.source, self.source])
        self.assertEqual((workspace._sent_ids, workspace._reopened_ids), (set(), set()))

    def test_removing_takes_the_whole_group_and_locked_layers_like_the_mac(self):
        workspace = self.workspace(2)
        one, two, three = cover(workspace, .1), cover(workspace, .3), cover(workspace, .5)
        workspace.group_selected({one, two})
        workspace.selectionID = two
        workspace.update_selected(locked=True)
        workspace.distribute_layers()
        # One member is selected: its group goes everywhere, the locked member included.
        workspace.selectionID = one
        self.assertEqual(workspace.layers_everywhere(), (4, 2))
        self.assertEqual(workspace.remove_layers_everywhere(), (4, 2))
        self.assertEqual(ids(workspace.pages[0]), [three])
        self.assertEqual(len(ids(workspace.pages[1])), 1)

    def test_reopened_drawings_match_by_shape_and_different_drawings_stay(self):
        saved = self.workspace(2)
        saved.add_drawing('arrow', [[.1, .1], [.4, .4]])
        saved.set_page(1)
        saved.add_drawing('arrow', [[.1, .1], [.4, .4]])
        saved.add_drawing('arrow', [[.1, .1], [.4, .4]], width=.02)
        project = Path(self.temp.name) / 'drawings.bluraction'
        saved.save_project(project)
        reopened = Workspace()
        reopened.load_project(project)
        reopened.set_page(0)
        reopened.selectionID = ids(reopened.page)[0]
        self.assertEqual(reopened.remove_layers_everywhere(), (2, 2))
        self.assertEqual([drawing['lineWidth'] for drawing in reopened.pages[1].state['drawings']], [.02])

    def test_busy_and_single_page_change_nothing(self):
        single = self.workspace(1)
        cover(single, .1)
        self.assertEqual(single.distribute_layers(), (1, 0))
        workspace = self.workspace(2)
        first = cover(workspace, .1)
        before = deepcopy([page.state for page in workspace.pages])
        workspace.busy = True
        with self.assertRaises(ValueError):
            workspace.distribute_layers()
        with self.assertRaises(ValueError):
            workspace.remove_layers_everywhere({first})
        workspace.busy = False
        self.assertEqual([page.state for page in workspace.pages], before)
        self.assertEqual(workspace.unsent_ids(), {first})


def rects_of(state):
    return [(shape['origin'], shape['size']) for region in state['regions'] for shape in region['shape'].values()]


class AllPagesWindowTests(unittest.TestCase):
    PAGES = 3

    def setUp(self):
        for name, value in (('warning', QMessageBox.StandardButton.Ok), ('question', QMessageBox.StandardButton.Yes),
                            ('information', QMessageBox.StandardButton.Ok)):
            patcher = patch('platforms.windows.bluraction.ui.QMessageBox.' + name, return_value=value)
            setattr(self, name, patcher.start())
            self.addCleanup(patcher.stop)
        self.temp = tempfile.TemporaryDirectory()
        self.source = Path(self.temp.name) / 'synthetic.png'
        white_image(self.source)
        self.workspace = Workspace()
        self.workspace.load([self.source] * self.PAGES)
        self.window = BlurActionWindow(self.workspace)
        self.settle()

    def tearDown(self):
        self.settle()
        self.assertFalse(self.workspace.busy)
        self.workspace.dirty = False
        self.window.close()
        self.spin_until(lambda: not self.window.canvas.preview_queue.busy)
        self.temp.cleanup()
        self.assertEqual(self.warning.call_count, 0, f'Unexpected UI errors: {self.warning.call_args_list}')

    def spin_until(self, predicate):
        deadline = time.monotonic() + 10
        while not predicate() and time.monotonic() < deadline:
            APP.processEvents()
            time.sleep(.005)
        self.assertTrue(predicate(), 'Synthetic window did not settle')

    def settle(self):
        self.spin_until(lambda: not self.workspace.busy and self.window._thread is None
                        and not self.window.canvas.preview_pending and not self.window.canvas.preview_queue.busy)

    def turn(self, index):
        """The real page turn: it swaps the workspace for a clone on a worker."""
        self.settle()
        self.window.change_page(index - self.workspace.index)
        self.spin_until(lambda: self.workspace.index == index and not self.workspace.busy
                        and self.window._thread is None)
        self.settle()

    def add_cover(self, x):
        self.settle()
        self.window.create_item('cover_rectangle', [[x, .1], [x + .1, .2]])
        self.settle()

    def count(self):
        return len(self.workspace.page.state['regions'])

    def select(self, identifier):
        self.workspace.selectionID = identifier
        self.window.refresh()

    def asked(self):
        return self.question.call_args[0][2]

    def test_apply_to_all_pages_button_keeps_edits_made_on_other_pages(self):
        self.assertEqual(self.window.copy_all_button.text(), '새 작업을 모든 페이지에 적용…')
        self.assertTrue(self.window.copy_all_button.isEnabled())
        self.add_cover(.1)

        # Declining the confirmation changes nothing and remembers nothing.
        self.question.return_value = QMessageBox.StandardButton.No
        self.window.copy_all_button.click()
        self.assertEqual([len(page.state['regions']) for page in self.workspace.pages], [1, 0, 0])
        self.question.return_value = QMessageBox.StandardButton.Yes
        self.window.copy_all_button.click()
        self.assertIn('이 쪽에서 새로 만든 1개를 모든 페이지에 추가할까요?', self.asked())
        self.assertEqual([len(page.state['regions']) for page in self.workspace.pages], [1, 1, 1])
        self.assertIn('1개를 2쪽에 추가했습니다', self.window.statusBar().currentMessage())

        # Turning pages drops the selection; with nothing new the button only explains.
        self.turn(2)
        self.turn(0)
        asked = self.question.call_count
        self.window.copy_all_button.click()
        self.assertEqual(self.question.call_count, asked)
        self.assertEqual(self.window.statusBar().currentMessage(), self.window.NOTHING_NEW_FOR_ALL_PAGES)

        # Page 2: undo the copy and add two covers by hand.
        self.turn(1)
        self.assertEqual(self.count(), 1)
        self.window.actions['undo'].trigger()
        self.assertEqual(self.count(), 0)
        self.add_cover(.3)
        self.add_cover(.5)
        by_hand = deepcopy(self.workspace.page.state['regions'])

        # Page 1: two more covers, then apply again. Both travel although only the last
        # one drawn is selected, and the cover sent before does not.
        self.turn(0)
        self.add_cover(.6)
        self.add_cover(.8)
        self.assertEqual(self.count(), 3)
        self.window.copy_all_button.click()
        self.assertIn('이 쪽에서 새로 만든 2개를 모든 페이지에 추가할까요?', self.asked())
        self.turn(1)
        self.assertEqual(self.count(), 4)
        self.assertEqual(self.workspace.page.state['regions'][:2], by_hand)
        self.window.actions['undo'].trigger()
        self.assertEqual(self.workspace.page.state['regions'], by_hand)
        self.turn(2)
        self.assertEqual(self.count(), 3)

        # With nothing new, a selected cover is sent again; pages that hold it are skipped.
        self.turn(0)
        self.select(next(iter(self.workspace.page.state['regions'][0]['shape'].values()))['id'])
        self.window.copy_all_button.click()
        self.assertIn('이미 적용한 선택 항목 1개를 모든 페이지에 다시 추가할까요?', self.asked())
        self.turn(1)
        self.assertEqual(self.count(), 3)
        self.turn(2)
        self.assertEqual(self.count(), 3)

    def test_remove_from_all_pages_clears_this_page_and_other_pages_with_undo(self):
        self.assertEqual(self.window.remove_all_button.text(), '선택한 것을 모든 페이지에서 빼기…')
        self.assertTrue(self.window.remove_all_button.isEnabled())
        self.add_cover(.1)
        self.window.copy_all_button.click()
        # Page 2 moves its copy and adds its own cover.
        self.turn(1)
        self.select(next(iter(self.workspace.page.state['regions'][0]['shape'].values()))['id'])
        self.window.perform(lambda: self.workspace.move_selected(.4, .4))
        self.add_cover(.6)
        own = deepcopy(self.workspace.page.state['regions'][1])
        self.assertEqual(self.count(), 2)
        self.turn(0)

        # Nothing selected: nothing is removed and nothing is asked.
        asked = self.question.call_count
        self.window.remove_all_button.click()
        self.assertEqual(self.question.call_count, asked)
        self.assertEqual(self.window.statusBar().currentMessage(), '모든 페이지에서 뺄 가림이나 그림을 먼저 선택하세요.')
        self.assertEqual([len(page.state['regions']) for page in self.workspace.pages], [1, 2, 1])

        self.select(next(iter(self.workspace.page.state['regions'][0]['shape'].values()))['id'])
        self.window.remove_all_button.click()
        self.assertIn('선택한 것과 그 복사본 3개를 3쪽에서 뺄까요?', self.asked())
        self.assertIn('3개를 3쪽에서 뺐습니다', self.window.statusBar().currentMessage())
        self.assertEqual(self.count(), 0)
        self.turn(1)
        self.assertEqual(self.workspace.page.state['regions'], [own])
        self.turn(2)
        self.assertEqual(self.count(), 0)
        self.window.actions['undo'].trigger()
        self.assertEqual(self.count(), 1)
        self.turn(0)
        self.window.actions['undo'].trigger()
        self.assertEqual(self.count(), 1)
        self.turn(1)
        self.window.actions['undo'].trigger()
        self.assertEqual(self.count(), 2)

    def test_both_buttons_do_nothing_while_busy(self):
        self.add_cover(.1)
        before = deepcopy([page.state for page in self.workspace.pages])
        self.workspace.busy = True
        self.window.refresh()
        self.assertFalse(self.window.copy_all_button.isEnabled())
        self.assertFalse(self.window.remove_all_button.isEnabled())
        self.window.copy_all()
        self.window.remove_from_all()
        self.workspace.busy = False
        self.window.refresh()
        self.assertEqual(self.question.call_count, 0)
        self.assertEqual([page.state for page in self.workspace.pages], before)
        self.assertEqual(self.workspace.unsent_ids(), set(sum(([s['id'] for s in shapes(p)] for p in self.workspace.pages), [])))


class SinglePageWindowTests(AllPagesWindowTests):
    PAGES = 1

    test_apply_to_all_pages_button_keeps_edits_made_on_other_pages = None
    test_remove_from_all_pages_clears_this_page_and_other_pages_with_undo = None
    test_both_buttons_do_nothing_while_busy = None

    def test_single_page_document_cannot_use_either_button(self):
        self.add_cover(.1)
        self.assertFalse(self.window.copy_all_button.isEnabled())
        self.assertFalse(self.window.remove_all_button.isEnabled())
        self.window.copy_all()
        self.window.remove_from_all()
        self.assertEqual(self.question.call_count, 0)
        self.assertEqual(len(self.workspace._undo[0]), 1)


if __name__ == '__main__':
    unittest.main()

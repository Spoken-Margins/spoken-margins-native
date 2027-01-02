#!/usr/bin/env python3
"""The Python tests that read the app's Swift sources and the files beside them (#5220).

A PR that added a button the mini-player keep-out forbids, a tap frame under 44 pt or a share glyph could pass its own
checks and fail only in the merge queue: #5157 on 2026-11-23 (`test_mini_player_keep_out`, `test_outer_tap_frame`,
`test_share_export_glyphs`). Since #5281 every PR runs all runner tests, these included. This list is what to run
locally for a change under App/ or Packages/ (about a minute), and the lane's readers scope (verify-tests.py
RUNNER_TEST_READERS) runs it on an App-only diff.

  python3 scripts/swift_scan_tests.py          run the scans (do this for any change under App/ or Packages/)
  python3 scripts/swift_scan_tests.py --list   print the modules

A new test that reads App/ or Packages/ joins SCANS with one line. `test_swift_scan_tests.py` finds every test module
that names a path under App/ or Packages/, itself or through a scripts/ module it loads, and fails unless the module
is in SCANS or in NOT_SCANS with a reason.

How the list was made (2026-11-24): each such module was run on this tree and on a copy with App/ and Packages/
removed. The ones that failed only in the copy read the tree (a few also read Info.plist or docs that name Swift
files); six guards that pass on an empty tree (container identifiers, outer tap frame, negative sleeps, ordered
store requests, repeat triggers, failed recorder start) were added by reading them. Together they ran in 25 to 60 s in one
process (a cloud box, a hosted runner).
"""
import re
import sys
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
TESTS = SCRIPTS / 'tests'
# A module may read the app's tree when it names an App/ or Packages/ path: a Swift file, or a file beside the Swift
# code such as App/SpokenMarginsApp/Info.plist, which an app PR changes just the same.
TREE_PATH = re.compile(r'''["'](?:App|Packages)(?:/[^"'\n]*)?["']''')
LOADED = re.compile(r'''^\s*(?:import|from)\s+([A-Za-z_]\w*)|["']([\w-]+)\.py["']''', re.M)

SCANS = (
    'test_calendar_privacy_guard', 'test_margin_ways_taught',
    'test_terms_held_start',
    'test_approximate_placement_readers',
    'test_accent_color_wiring', 'test_week_grouping_trial', 'test_app_shortcuts_bundle', 'test_app_intent_no_siri', 'test_release_launch', 'test_adaptive_stack_fit', 'test_app_test_negative_sleeps', 'test_app_test_poll_loops',
    'test_app_simulator_skips', 'test_article_entry_followups', 'test_assignment_keep_together_doors', 'test_baseline_build_34', 'test_core_env_skips', 'test_beat_kindle_job_table', 'test_building_md',
    'test_book_session_sheets_a11y', 'test_camera_wording', 'test_collection_word', 'test_container_identifiers', 'test_dark_environment_sheets', 'test_deleted_margin_closes_detail', 'test_dark_plate_toolbar_glass', 'test_diagnostics_writers', 'test_dark_toolbar_background_visible', 'test_designated_agent_links',
    'test_dock_dynamic_type', 'test_dynamic_type_add_and_browse', 'test_dynamic_type_clock_and_titles', 'test_dynamic_type_following_rows',
    'test_dynamic_type_library_rows', 'test_dynamic_type_live_activity', 'test_dynamic_type_your_ai', 'test_filled_button_contrast', 'test_filled_button_labels', 'test_flow_map',
    'test_first_margin_prompt_pinned', 'test_getting_started_tick_wiring', 'test_model_defaults_getters', 'test_following_row_more_menu', 'test_friend_help', 'test_friend_path_words', 'test_hosted_app_paths', 'test_import_navigation_gate',
    'test_increase_contrast_wiring', 'test_interjection_writes', 'test_item_screen_nested_lazy_stacks', 'test_listener_error_text_guard',
    'test_launch_library_read_off_main', 'test_list_row_presentations', 'test_listener_tap_opens_off_main', 'test_listener_words', 'test_live_activity_colors', 'test_live_activity_watch_family', 'test_main_thread_labels', 'test_main_thread_reads', 'test_no_automatic_mixing', 'test_no_automatic_resume_paths',
    'test_map_text_gate', 'test_microphone_wording', 'test_no_phase_animator', 'test_mini_player_keep_out', 'test_opml_import_done_closes_host',
    'test_ordered_store_requests', 'test_outer_tap_frame', 'test_overview_docs', 'test_package_resolved',
    'test_package_watch', 'test_phone_build_gate', 'test_playback_one_share', 'test_floating_card_slot', 'test_margin_words_reach_open_player', 'test_playback_now_per_item', 'test_playback_stack_boundaries', 'test_playback_clock_followers', 'test_podcast_anchor_benchmark', 'test_publisher_audio_admission_gate',
    'test_public_source_check_callers', 'test_recorder_failed_start', 'test_redraw_guarded_screen_dismiss', 'test_reduce_motion', 'test_release_gate',
    'test_repeat_trigger_scan', 'test_resume_owners', 'test_retired_names', 'test_row_accessibility_actions', 'test_rows_stay_put',
    'test_screen_change_cue', 'test_screen_title_heading', 'test_search_field_keyboard', 'test_segmented_picker_guard',
    'test_selected_checkmarks_hidden', 'test_selected_trait', 'test_settings_info', 'test_notes_folder_row', 'test_settings_form_observation', 'test_server_contact_consent', 'test_sessionkit_test_inputs',
    'test_share_cleanup_words', 'test_share_extension_file_work_off_main', 'test_share_export_glyphs', 'test_share_sheet_observation', 'test_share_link_flag_symbols', 'test_share_link_policy_pages', 'test_privacy_page_wording', 'test_share_preview_no_packet_codes', 'test_share_review_card_words',
    'test_sharing_kit', 'test_shipped_compat_filter', 'test_siri_phrases', 'test_smallest_type_guard', 'test_sqlite_step_errors',
    'test_swiftui_watchers_on_conditional', 'test_system_callback_isolation', 'test_tab_sheet_plays_after_close', 'test_tap_target_styles', 'test_task_cost_map', 'test_test_clock_ceilings', 'test_thread_pause_in_c',
    'test_third_party_notices', 'test_tracked_presentations', 'test_type3_lookup_gate', 'test_ui_test_fold_labels', 'test_ui_test_guided_tour_fetch',
    'test_ui_test_hooks_debug_only', 'test_ui_test_pause_before_menu', 'test_ui_test_scroll_view_lookups', 'test_ui_test_waiter_messages', 'test_voiceover_label_nits', 'test_whole_title_labels',
    'test_watch_saves_before_removing', 'test_ink_stills',
    # test_main_thread_reads (#6496) also runs as the portable plan's main-thread-reads step, but a session that
    # runs only this list met a baseline drift as a red check hours after arming (four PRs on 2026-12-18).
    # This list's own guard, so a PR that adds a test reading App/ learns on its own check that it must list it.
    'test_swift_scan_tests',
)

PIPELINE = ('tests the lane, CI, release or repository tools; App/ and Packages/ appear in it only as path inputs '
            'or fixtures, and the merge group runs it with every runner test')
CONTRACTS = ('checks contracts, fixtures or catalog data, not a rule on the Swift code; the portable plan\'s contracts '
             'step validates the tree')
NOT_SCANS = {
    'test_hosted_web_paths': ('reads Web/ sources and the hosted-web path filter (#7264); its App/ and Packages/ paths are '
                              'made-up names the filter must skip'),
    'test_linux_app_check': ('tests the Linux app check\'s result rules and its trial (#7291) on made-up results; it '
                             'reads no Swift'),
    'test_lane_built_from': ('tests the desk build record (#6997) on temporary git repos it makes itself; its '
                             '`App`/`Packages` names are the build-input list and a stand-in test file, never the '
                             'real Swift tree'),
    'test_main_t3': PIPELINE,
    'test_android_compile_scope': ('tests which Android compile steps a change runs (#7012); Packages/ paths appear '
                                   'only as made-up changed file names'),
    'test_batch_compile_check': ('tests the optional batch compile check (#6469); App/ paths appear only in made-up '
                                 'xcodebuild error lines and in a throwaway git repository it builds'),
    'test_dep_vuln_watch': ('tests the weekly dependency vulnerability watch (#6273); it reads only the bundled '
                            'JavaScript notices under App/, never Swift source'),
    'test_owner_build_watch': ('tests the stale owner build alarm (#6703); App/ paths appear only as made-up changed '
                               'file names in a fake GitHub compare'),
    'test_testflight_owner': ('tests the owner TestFlight upload (#6036); App/ and Packages/ appear in it and in '
                              'testflight_owner.py only as the paths that count as an app change'),
    'test_conflict_resolver': PIPELINE,
    'test_check_build29_database': ('checks that Build 29 opens the database, on its own fixtures; it reads only '
                                    'SessionKit\'s Package.resolved, which sends a PR to the Mac checks'),
    'test_sm_build_cache': PIPELINE,
    'test_xcresult_attachments': PIPELINE,
    'test_catalog_packs_contract': CONTRACTS,
    'test_check_gitleaks': PIPELINE,
    'test_check_public_tree': PIPELINE,
    'test_ci_harness': PIPELINE,
    'test_ci_model': PIPELINE,
    'test_ci_step_budgets': PIPELINE,
    'test_codeowners': PIPELINE,
    'test_conflict_report': PIPELINE,
    'test_daily_phone_plan': PIPELINE,
    'test_deploy_check': PIPELINE,
    'test_design_context': PIPELINE,  # both load design_queue, which names App/ only to tell app code in a PR's file list
    'test_design_queue': PIPELINE,
    'test_diagnostics_hangs': PIPELINE,
    'test_fast_portable': PIPELINE,
    'test_fast_split_plans': PIPELINE,
    'test_hosted_package_cache': PIPELINE,
    'test_hot_file_ratchet': PIPELINE,
    'test_hot_file_ratchet_fast_step': PIPELINE,
    'test_lane_audio_window': PIPELINE,
    'test_lane_guard': PIPELINE,
    'test_lane_inherited_holds': PIPELINE,
    'test_lane_ledger': PIPELINE,
    'test_lane_merge_rules': PIPELINE,
    'test_lane_slots': PIPELINE,
    'test_lane_t3': PIPELINE,
    'test_linux_core_tests': PIPELINE,
    'test_mac_checks_scope': PIPELINE,
    'test_merge_group_one_mac': PIPELINE,
    'test_main_t3_bisect': PIPELINE,
    'test_merge_policy': PIPELINE,
    'test_ops_checkout': PIPELINE,
    'test_owner_tap_alert': PIPELINE,
    'test_phone_build': PIPELINE,
    'test_plan_timeout': PIPELINE,
    'test_portable_formats': CONTRACTS,
    'test_pr_issue_link': PIPELINE,
    'test_quiz_page': CONTRACTS,
    'test_taster_link_page': CONTRACTS,
    'test_rank_main_thread_reads': PIPELINE,
    'test_real_use_proof': PIPELINE,
    'test_required_check_dispatch': PIPELINE,
    'test_research_tests': PIPELINE,
    'test_sessionkit_pass': PIPELINE,
    'test_sessionkit_steps': PIPELINE,
    'test_shipped_compat_step': PIPELINE,
    'test_slow_tier': PIPELINE,
    'test_sm_project_sync': PIPELINE,
    'test_sm_status': PIPELINE,
    'test_sm_sweep': PIPELINE,  # rule 16 names App/ paths only to tell a sharing screen from a PR's file list (#5696)
    'test_split_move': PIPELINE,
    'test_starter_catalog': CONTRACTS,
    'test_test_scope': PIPELINE,
    'test_test_trust_own_commits': PIPELINE,
    'test_tools_step': PIPELINE,
    'test_validate_contracts': CONTRACTS,
    'test_verification': PIPELINE,
    'test_verify_inputs': PIPELINE,
    'test_voice_catalog': CONTRACTS,
    'test_web_step_node': PIPELINE,
    'test_xcodebuild_finish': PIPELINE,
}


def names_swift_tree(text):
    return bool(TREE_PATH.search(text))


def swift_tree_readers(scripts=SCRIPTS):
    """{test module: why} for every scripts/tests module that names a path under App/ or Packages/, itself or through a scripts/
    module it imports or loads by file name. This module and its own test are left out: they name it to find it."""
    own = {Path(__file__).stem, 'test_' + Path(__file__).stem}
    guards = {path.stem for path in scripts.glob('*.py')
              if path.stem not in own and names_swift_tree(path.read_text(encoding='utf-8'))}
    found = {}
    for path in sorted((scripts / 'tests').glob('test_*.py')):
        if path.stem in own:
            continue
        text = path.read_text(encoding='utf-8')
        why = ['itself'] if names_swift_tree(text) else []
        loaded = {a or b for a, b in LOADED.findall(text)}
        why += sorted(loaded & guards)
        if why:
            found[path.stem] = why
    return found


def suite():
    sys.path.insert(0, str(TESTS))
    return unittest.defaultTestLoader.loadTestsFromNames(SCANS)


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if argv == ['--list']:
        print('\n'.join(SCANS))
        return 0
    if argv:
        print(__doc__, file=sys.stderr)
        return 2
    result = unittest.TextTestRunner().run(suite())
    return 0 if result.wasSuccessful() else 1


if __name__ == '__main__':
    sys.exit(main())

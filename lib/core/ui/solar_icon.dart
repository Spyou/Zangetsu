import 'package:flutter/material.dart';
import 'package:solar_icons/solar_icons.dart';

/// Filled counterparts for shared mobile controls that accept Material icons.
/// Callers can also supply a Solar Bold icon or a custom provider glyph directly.
IconData solarIcon(IconData icon) => switch (icon) {
  Icons.add_rounded => SolarIconsBold.plus,
  Icons.add_circle_outline_rounded => SolarIconsBold.addCircle,
  Icons.remove_rounded => SolarIconsBold.minus,
  Icons.remove_circle_outline_rounded => SolarIconsBold.minusCircle,
  Icons.arrow_back_ios_new ||
  Icons.arrow_back_ios_new_rounded ||
  Icons.chevron_left_rounded ||
  Icons.chevron_left => SolarIconsBold.altArrowLeft,
  Icons.arrow_back || Icons.arrow_back_rounded => SolarIconsBold.arrowLeft,
  Icons.arrow_forward_rounded => SolarIconsBold.arrowRight,
  Icons.chevron_right_rounded ||
  Icons.chevron_right => SolarIconsBold.altArrowRight,
  Icons.expand_more_rounded ||
  Icons.keyboard_arrow_down_rounded => SolarIconsBold.altArrowDown,
  Icons.keyboard_arrow_up_rounded => SolarIconsBold.altArrowUp,
  Icons.keyboard_double_arrow_right_rounded =>
    SolarIconsBold.doubleAltArrowRight,
  Icons.arrow_outward_rounded ||
  Icons.open_in_new_rounded => SolarIconsBold.arrowRightUp,
  Icons.close_rounded => SolarIconsBold.closeCircle,
  Icons.autorenew_rounded ||
  Icons.restart_alt_rounded ||
  Icons.refresh_rounded => SolarIconsBold.refresh,
  Icons.menu_rounded => SolarIconsBold.hamburgerMenu,
  Icons.check || Icons.check_rounded => SolarIconsBold.verifiedCheck,
  Icons.check_circle_outline ||
  Icons.check_circle_rounded ||
  Icons.published_with_changes_rounded ||
  Icons.check_circle_outline_rounded => SolarIconsBold.checkCircle,
  Icons.history_outlined ||
  Icons.history_rounded ||
  Icons.restore_rounded => SolarIconsBold.history,
  Icons.timer_outlined ||
  Icons.timer_rounded ||
  Icons.update_rounded => SolarIconsBold.stopwatchPlay,
  Icons.hourglass_bottom_rounded ||
  Icons.timelapse_rounded => SolarIconsBold.hourglass,
  Icons.search || Icons.search_rounded => SolarIconsOutline.roundedMagnifier,
  Icons.search_off_rounded => SolarIconsBold.magnifierBug,
  Icons.filter_list_rounded ||
  Icons.filter_list_outlined => SolarIconsBold.filter,
  Icons.tune_rounded => SolarIconsBold.tuning_2,
  Icons.filter_list_off_rounded => SolarIconsBold.listCross,
  Icons.more_horiz_rounded => SolarIconsBold.menuDotsCircle,
  Icons.more_vert_rounded => SolarIconsBold.menuDots,
  Icons.download_outlined ||
  Icons.download_rounded ||
  Icons.file_download_outlined => SolarIconsBold.download,
  Icons.downloading_outlined ||
  Icons.downloading_rounded => SolarIconsBold.downloadMinimalistic,
  Icons.notifications_none_rounded ||
  Icons.notifications_rounded ||
  Icons.notifications_outlined => SolarIconsBold.bell,
  Icons.notifications_active_rounded => SolarIconsBold.bellBing,
  Icons.notifications_off_rounded => SolarIconsBold.bellOff,
  Icons.person_outline_rounded ||
  Icons.person_outline ||
  Icons.person_rounded => SolarIconsBold.userRounded,
  Icons.group_rounded ||
  Icons.groups_2_outlined ||
  Icons.people_outline_rounded => SolarIconsBold.usersGroupRounded,
  Icons.manage_accounts_outlined => SolarIconsBold.userId,
  Icons.extension_outlined || Icons.extension_rounded => SolarIconsBold.widget,
  Icons.play_arrow_rounded => SolarIconsBold.play,
  Icons.play_circle_outline ||
  Icons.smart_display_outlined ||
  Icons.play_circle_filled_rounded ||
  Icons.play_circle_outline_rounded => SolarIconsBold.playCircle,
  Icons.pause_rounded => SolarIconsBold.pause,
  Icons.pause_circle_outline_rounded => SolarIconsBold.pauseCircle,
  Icons.skip_next_outlined ||
  Icons.skip_next ||
  Icons.skip_next_rounded => SolarIconsBold.skipNext,
  Icons.skip_previous_rounded => SolarIconsBold.skipPrevious,
  Icons.forward_10 => SolarIconsBold.rewind10SecondsForward,
  Icons.fast_forward_rounded ||
  Icons.fast_forward_outlined => SolarIconsBold.rewindForward,
  Icons.fullscreen_rounded ||
  Icons.fit_screen_outlined ||
  Icons.crop_free_rounded ||
  Icons.fit_screen_rounded ||
  Icons.fullscreen ||
  Icons.open_in_full_rounded => SolarIconsBold.fullScreen,
  Icons.close_fullscreen_rounded => SolarIconsBold.quitFullScreen,
  Icons.screen_rotation ||
  Icons.screen_rotation_outlined ||
  Icons.screen_rotation_rounded => SolarIconsBold.smartphoneRotateOrientation,
  Icons.screen_lock_portrait_outlined => SolarIconsBold.smartphoneRotate2,
  Icons.volume_up_rounded => SolarIconsBold.volumeLoud,
  Icons.volume_off_rounded => SolarIconsBold.volumeCross,
  Icons.subtitles_outlined ||
  Icons.subtitles_rounded => SolarIconsBold.subtitles,
  Icons.surround_sound_outlined ||
  Icons.headphones_outlined => SolarIconsBold.headphonesRound,
  Icons.bookmark_border_rounded ||
  Icons.bookmark_rounded => SolarIconsBold.bookmark,
  Icons.playlist_add_check_rounded => SolarIconsBold.playlist,
  Icons.menu_book_rounded || Icons.menu_book_outlined => SolarIconsBold.book,
  Icons.auto_stories_rounded ||
  Icons.auto_stories_outlined => SolarIconsBold.book2,
  Icons.ios_share_rounded || Icons.share_rounded => SolarIconsBold.share,
  Icons.public_rounded ||
  Icons.language_outlined ||
  Icons.language_rounded => SolarIconsBold.global,
  Icons.star_outline_rounded || Icons.star_rounded => SolarIconsBold.start1,
  Icons.favorite_border_rounded ||
  Icons.favorite_rounded => SolarIconsBold.heart,
  Icons.chat_bubble_outline_rounded ||
  Icons.forum_outlined => SolarIconsBold.chatRound,
  Icons.edit_rounded => SolarIconsBold.pen,
  Icons.delete_outline_rounded ||
  Icons.delete_rounded => SolarIconsBold.trashBin2,
  Icons.image_outlined => SolarIconsBold.gallery,
  Icons.palette_outlined => SolarIconsBold.palette,
  Icons.format_paint_outlined => SolarIconsBold.paintRoller,
  Icons.colorize_rounded => SolarIconsBold.pipette,
  Icons.filter_b_and_w_rounded => SolarIconsBold.filters,
  Icons.format_color_fill_rounded => SolarIconsBold.waterdrop,
  Icons.dark_mode_outlined ||
  Icons.dark_mode_rounded ||
  Icons.bedtime_outlined ||
  Icons.bedtime_rounded => SolarIconsBold.moon,
  Icons.auto_awesome_rounded ||
  Icons.auto_awesome_outlined => SolarIconsBold.stars,
  Icons.movie_outlined ||
  Icons.video_settings_outlined => SolarIconsBold.videoFrame,
  Icons.animation_outlined ||
  Icons.auto_awesome_motion_outlined ||
  Icons.hd_outlined ||
  Icons.high_quality_outlined ||
  Icons.high_quality_rounded ||
  Icons.video_library_outlined => SolarIconsBold.clapperboard,
  Icons.view_carousel_outlined => SolarIconsBold.presentationGraph,
  Icons.dock_rounded => SolarIconsBold.sidebarMinimalistic,
  Icons.display_settings_outlined ||
  Icons.dashboard_customize_outlined => SolarIconsBold.windowFrame,
  Icons.vertical_split_rounded => SolarIconsBold.sidebar,
  Icons.view_agenda_outlined => SolarIconsBold.postsCarouselHorizontal,
  Icons.view_stream_outlined => SolarIconsBold.postsCarouselVertical,
  Icons.grid_view_rounded || Icons.category_outlined => SolarIconsBold.widget,
  Icons.settings_rounded || Icons.settings_outlined => SolarIconsBold.settings,
  Icons.connected_tv_rounded ||
  Icons.tv_outlined ||
  Icons.screenshot_monitor_outlined => SolarIconsBold.tv,
  Icons.smartphone_rounded => SolarIconsBold.smartphone,
  Icons.picture_in_picture_alt_outlined ||
  Icons.picture_in_picture_alt_rounded => SolarIconsBold.pip,
  Icons.width_full_outlined => SolarIconsBold.fullScreenSquare,
  Icons.format_align_justify_rounded => SolarIconsBold.list,
  Icons.output => SolarIconsBold.screenShare,
  Icons.title_rounded || Icons.text_fields_rounded => SolarIconsBold.text,
  Icons.format_size_rounded ||
  Icons.font_download_outlined => SolarIconsBold.textField,
  Icons.format_textdirection_r_to_l_rounded => SolarIconsBold.textSquare,
  Icons.format_line_spacing_rounded => SolarIconsBold.paragraphSpacing,
  Icons.format_indent_increase_rounded => SolarIconsBold.listArrowUp,
  Icons.format_list_numbered_rounded ||
  Icons.low_priority_rounded => SolarIconsBold.checklist,
  Icons.list_alt_rounded ||
  Icons.view_list_rounded ||
  Icons.remove_done_rounded => SolarIconsBold.listCheck,
  Icons.g_translate_outlined ||
  Icons.translate_outlined ||
  Icons.translate_rounded => SolarIconsBold.translation,
  Icons.keyboard_alt_outlined => SolarIconsBold.keyboard,
  Icons.gamepad_outlined => SolarIconsBold.gamepad,
  Icons.touch_app_outlined => SolarIconsBold.cursor,
  Icons.swipe_outlined => SolarIconsBold.handStars,
  Icons.layers_outlined || Icons.layers_rounded => SolarIconsBold.layers,
  Icons.gradient_outlined ||
  Icons.blur_on_rounded ||
  Icons.gradient_rounded => SolarIconsBold.radialBlur,
  Icons.swap_horiz_rounded => SolarIconsBold.transferHorizontal,
  Icons.swap_vert_rounded ||
  Icons.unfold_more_rounded => SolarIconsBold.transferVertical,
  Icons.first_page_rounded => SolarIconsBold.doubleAltArrowLeft,
  Icons.last_page_rounded => SolarIconsBold.doubleAltArrowRight,
  Icons.crop_outlined ||
  Icons.crop_landscape_rounded ||
  Icons.crop_portrait_rounded => SolarIconsBold.crop,
  Icons.code_rounded => SolarIconsBold.code,
  Icons.science_outlined || Icons.biotech_outlined => SolarIconsBold.testTube,
  Icons.bug_report_outlined => SolarIconsBold.bug,
  Icons.cleaning_services_outlined => SolarIconsBold.broom,
  Icons.coffee_rounded => SolarIconsBold.teaCup,
  Icons.storage_rounded => SolarIconsBold.database,
  Icons.dns_rounded || Icons.dns_outlined => SolarIconsBold.server,
  Icons.sd_storage_outlined ||
  Icons.sd_storage_rounded => SolarIconsBold.sdCard,
  Icons.memory_outlined || Icons.memory_rounded => SolarIconsBold.cpu,
  Icons.signal_cellular_alt_rounded => SolarIconsBold.chart,
  Icons.wifi_off_rounded => SolarIconsBold.cloudCross,
  Icons.cloud_off_rounded || Icons.cloud_off => SolarIconsBold.cloudBolt,
  Icons.cloud_sync_outlined => SolarIconsBold.cloud,
  Icons.folder_open_outlined || Icons.folder_rounded => SolarIconsBold.folder,
  Icons.vpn_key_outlined => SolarIconsBold.key,
  Icons.lock_rounded || Icons.lock_outline_rounded => SolarIconsBold.lock,
  Icons.lock_open_rounded => SolarIconsBold.lockUnlocked,
  Icons.vpn_lock_outlined => SolarIconsBold.lockKeyhole,
  Icons.shield_outlined ||
  Icons.shield_rounded ||
  Icons.health_and_safety_outlined => SolarIconsBold.shieldCheck,
  Icons.info_outline_rounded => SolarIconsBold.infoCircle,
  Icons.help_outline ||
  Icons.help_outline_rounded => SolarIconsBold.questionCircle,
  Icons.warning_amber_rounded ||
  Icons.error_outline => SolarIconsBold.dangerTriangle,
  Icons.block_outlined ||
  Icons.do_not_disturb_on_rounded => SolarIconsBold.forbiddenCircle,
  Icons.visibility_outlined => SolarIconsBold.eye,
  Icons.visibility_off_outlined => SolarIconsBold.eyeClosed,
  Icons.link_rounded => SolarIconsBold.link,
  Icons.send_rounded => SolarIconsBold.plain,
  Icons.exit_to_app_outlined || Icons.logout_rounded => SolarIconsBold.logout,
  Icons.explore_outlined => SolarIconsBold.compass,
  Icons.hub_outlined => SolarIconsBold.structure,
  Icons.speed_rounded || Icons.speed_outlined => SolarIconsBold.speedometerMax,
  Icons.radio_button_checked_rounded => SolarIconsBold.recordSquare,
  Icons.radio_button_unchecked_rounded ||
  Icons.circle => SolarIconsBold.recordCircle,
  Icons.label_off_outlined => SolarIconsBold.tag,
  Icons.album_outlined => SolarIconsBold.vinyl,
  Icons.discord => SolarIconsBold.chatRoundDots,
  Icons.style_outlined => SolarIconsBold.widget_4,
  Icons.waves_rounded => SolarIconsBold.soundwave,
  Icons.drag_indicator_rounded => SolarIconsBold.reorder,
  Icons.eighteen_up_rating_outlined ||
  Icons.no_adult_content_outlined => SolarIconsBold.explicit,
  Icons.sync_rounded => SolarIconsBold.restart,
  Icons.system_update_rounded => SolarIconsBold.downloadSquare,
  Icons.cast || Icons.cast_connected => SolarIconsBold.screencast,
  Icons.fast_rewind_rounded => SolarIconsBold.rewindBack,
  Icons.hearing_rounded => SolarIconsBold.headphonesRoundSound,
  Icons.photo_camera_rounded => SolarIconsBold.camera,
  Icons.upload_file => SolarIconsBold.upload,
  Icons.volume_down_rounded => SolarIconsBold.volumeSmall,
  Icons.brightness_high_rounded ||
  Icons.brightness_medium_rounded ||
  Icons.brightness_low_rounded => SolarIconsBold.sun,
  Icons.add => SolarIconsBold.plus,
  Icons.backspace_outlined => SolarIconsBold.backspace,
  Icons.bookmark_outline => SolarIconsBold.bookmark,
  Icons.calendar_month_rounded => SolarIconsBold.calendar,
  Icons.clear_rounded ||
  Icons.close ||
  Icons.cancel_rounded => SolarIconsBold.closeCircle,
  Icons.cloud_outlined => SolarIconsBold.cloud,
  Icons.cloud_off_outlined => SolarIconsBold.cloudCross,
  Icons.delete_outline => SolarIconsBold.trashBin2,
  Icons.edit_outlined => SolarIconsBold.pen,
  Icons.error_outline_rounded => SolarIconsBold.dangerTriangle,
  Icons.expand_less => SolarIconsBold.altArrowUp,
  Icons.expand_more => SolarIconsBold.altArrowDown,
  Icons.hourglass_empty_rounded => SolarIconsBold.hourglass,
  Icons.login_rounded => SolarIconsBold.login,
  Icons.more_vert => SolarIconsBold.menuDots,
  Icons.mic_rounded || Icons.mic_none_rounded => SolarIconsBold.microphone,
  Icons.push_pin => SolarIconsBold.pin,
  Icons.shuffle_rounded => SolarIconsBold.shuffle,
  Icons.sync => SolarIconsBold.restart,
  Icons.tune => SolarIconsBold.tuning_2,
  Icons.visibility_off_rounded => SolarIconsBold.eyeClosed,
  _ => icon,
};

//! The parts of WebKitGTK 6.0 spaceherd uses. Ghostty's GTK bindings don't
//! include it.
const gio = @import("gio");
const glib = @import("glib");

pub const WebView = opaque {
    pub const typeOf = webkit_web_view_get_type;
    pub const loadUri = webkit_web_view_load_uri;
    pub const loadHtml = webkit_web_view_load_html;
    pub const reload = webkit_web_view_reload;
    pub const getUri = webkit_web_view_get_uri;
    pub const isLoading = webkit_web_view_is_loading;
    pub const setBackground = webkit_web_view_set_background_color;
    pub const getInspector = webkit_web_view_get_inspector;
    pub const getContentManager = webkit_web_view_get_user_content_manager;
    pub const callAsync = webkit_web_view_call_async_javascript_function;
    pub const callAsyncFinish = webkit_web_view_call_async_javascript_function_finish;
};
pub const Settings = opaque {
    pub const new = webkit_settings_new;
    pub const setClipboard = webkit_settings_set_javascript_can_access_clipboard;
    pub const setOpenWindows = webkit_settings_set_javascript_can_open_windows_automatically;
    pub const setDeveloperExtras = webkit_settings_set_enable_developer_extras;
    pub const setPageCache = webkit_settings_set_enable_page_cache;
    pub const allFeatures = webkit_settings_get_all_features;
    pub const setFeature = webkit_settings_set_feature_enabled;
};
pub const FeatureList = opaque {
    pub const len = webkit_feature_list_get_length;
    pub const get = webkit_feature_list_get;
    pub const unref = webkit_feature_list_unref;
};
pub const Feature = opaque {
    pub const identifier = webkit_feature_get_identifier;
};
pub const Inspector = opaque {
    pub const show = webkit_web_inspector_show;
};
pub const ContentManager = opaque {
    pub const addScript = webkit_user_content_manager_add_script;
    pub const register = webkit_user_content_manager_register_script_message_handler;
};
pub const UserScript = opaque {
    pub const new = webkit_user_script_new;
    pub const unref = webkit_user_script_unref;
};
pub const Session = opaque {
    pub const new = webkit_network_session_new;
    pub const cookies = webkit_network_session_get_cookie_manager;
};
pub const Cookies = opaque {
    pub const persist = webkit_cookie_manager_set_persistent_storage;
};
pub const Decision = opaque {
    pub const ignore = webkit_policy_decision_ignore;
    pub const download = webkit_policy_decision_download;
    pub const navigation = webkit_navigation_policy_decision_get_navigation_action;
    pub const isSupported = webkit_response_policy_decision_is_mime_type_supported;
};
pub const Navigation = opaque {
    pub const request = webkit_navigation_action_get_request;
};
pub const Request = opaque {
    pub const uri = webkit_uri_request_get_uri;
};
pub const Permission = opaque {
    pub const allow = webkit_permission_request_allow;
    pub const deny = webkit_permission_request_deny;
};
pub const Download = opaque {
    pub const setDestination = webkit_download_set_destination;
    pub const setAllowOverwrite = webkit_download_set_allow_overwrite;
    pub const cancel = webkit_download_cancel;
};
/// A JavaScript value.
pub const Value = opaque {
    pub const isBoolean = jsc_value_is_boolean;
    pub const toBoolean = jsc_value_to_boolean;
    pub const isUndefined = jsc_value_is_undefined;
    pub const toString = jsc_value_to_string;
    pub const toJson = jsc_value_to_json;
};

pub const Rgba = extern struct { red: f32, green: f32, blue: f32, alpha: f32 };
pub const load_finished: c_int = 3;
pub const policy = struct {
    pub const navigation: c_int = 0;
    pub const new_window: c_int = 1;
    pub const response: c_int = 2;
};
pub const frames = struct {
    pub const all: c_int = 0;
    pub const top: c_int = 1;
};

extern fn webkit_web_view_get_type() usize;
extern fn webkit_web_view_load_uri(*WebView, [*:0]const u8) void;
extern fn webkit_web_view_load_html(*WebView, [*:0]const u8, ?[*:0]const u8) void;
extern fn webkit_web_view_reload(*WebView) void;
extern fn webkit_web_view_get_uri(*WebView) ?[*:0]const u8;
extern fn webkit_web_view_is_loading(*WebView) c_int;
extern fn webkit_web_view_set_background_color(*WebView, *const Rgba) void;
extern fn webkit_web_view_get_inspector(*WebView) *Inspector;
extern fn webkit_web_view_get_user_content_manager(*WebView) *ContentManager;
extern fn webkit_web_view_call_async_javascript_function(*WebView, [*]const u8, isize, ?*glib.Variant, ?[*:0]const u8, ?[*:0]const u8, ?*gio.Cancellable, *const anyopaque, ?*anyopaque) void;
extern fn webkit_web_view_call_async_javascript_function_finish(*WebView, *gio.AsyncResult, *?*glib.Error) ?*Value;
extern fn webkit_settings_new() *Settings;
extern fn webkit_settings_set_javascript_can_access_clipboard(*Settings, c_int) void;
extern fn webkit_settings_set_javascript_can_open_windows_automatically(*Settings, c_int) void;
extern fn webkit_settings_set_enable_developer_extras(*Settings, c_int) void;
extern fn webkit_settings_set_enable_page_cache(*Settings, c_int) void;
extern fn webkit_settings_get_all_features() *FeatureList;
extern fn webkit_settings_set_feature_enabled(*Settings, *Feature, c_int) void;
extern fn webkit_feature_list_get_length(*FeatureList) usize;
extern fn webkit_feature_list_get(*FeatureList, usize) *Feature;
extern fn webkit_feature_list_unref(*FeatureList) void;
extern fn webkit_feature_get_identifier(*Feature) [*:0]const u8;
extern fn webkit_web_inspector_show(*Inspector) void;
extern fn webkit_user_content_manager_add_script(*ContentManager, *UserScript) void;
extern fn webkit_user_content_manager_register_script_message_handler(*ContentManager, [*:0]const u8, ?[*:0]const u8) c_int;
extern fn webkit_user_script_new([*:0]const u8, c_int, c_int, ?*const anyopaque, ?*const anyopaque) *UserScript;
extern fn webkit_user_script_unref(*UserScript) void;
extern fn webkit_network_session_new([*:0]const u8, [*:0]const u8) *Session;
extern fn webkit_network_session_get_cookie_manager(*Session) *Cookies;
extern fn webkit_cookie_manager_set_persistent_storage(*Cookies, [*:0]const u8, c_int) void;
extern fn webkit_policy_decision_ignore(*Decision) void;
extern fn webkit_policy_decision_download(*Decision) void;
extern fn webkit_navigation_policy_decision_get_navigation_action(*Decision) *Navigation;
extern fn webkit_response_policy_decision_is_mime_type_supported(*Decision) c_int;
extern fn webkit_navigation_action_get_request(*Navigation) *Request;
extern fn webkit_uri_request_get_uri(*Request) [*:0]const u8;
extern fn webkit_permission_request_allow(*Permission) void;
extern fn webkit_permission_request_deny(*Permission) void;
extern fn webkit_download_set_destination(*Download, [*:0]const u8) void;
extern fn webkit_download_set_allow_overwrite(*Download, c_int) void;
extern fn webkit_download_cancel(*Download) void;
extern fn jsc_value_is_boolean(*Value) c_int;
extern fn jsc_value_to_boolean(*Value) c_int;
extern fn jsc_value_is_undefined(*Value) c_int;
extern fn jsc_value_to_string(*Value) [*:0]u8;
extern fn jsc_value_to_json(*Value, c_uint) ?[*:0]u8;

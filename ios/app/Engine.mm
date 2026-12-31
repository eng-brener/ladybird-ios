/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/HashMap.h>
#include <AK/LexicalPath.h>
#include <AK/NeverDestroyed.h>
#include <AK/QuickSort.h>
#include <AK/Time.h>
#include <AK/Utf16String.h>
#include <LibCore/AnonymousBuffer.h>
#include <LibCore/EventLoop.h>
#include <LibCore/File.h>
#include <LibCore/IOSurface.h>
#include <LibCore/Promise.h>
#include <LibCore/System.h>
#include <LibCore/Timer.h>
#include <LibGfx/SharedImageBuffer.h>
#include <LibGfx/SystemTheme.h>
#include <LibMain/Main.h>
#include <LibWebCommon/HTML/InputMode.h>
#include <LibWebCommon/HTML/SelectItem.h>
#include <LibWebCommon/HTML/SelectedFile.h>
#include <LibWebCommon/Page/InputEvent.h>
#include <LibWebView/Application.h>
#include <LibWebView/PageBackingStores.h>
#include <LibWebView/URL.h>
#include <LibWebView/ViewImplementation.h>
#include <LibWebCommon/WebView/Utilities.h>

#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <sys/resource.h>

#import "Engine.h"
#import "InProcess.h"

@implementation EngineSelectItem
@end

@implementation EngineTabState
@end

// NB: Everything here but the class at the end runs on the thread of the engine.

static __weak id<EngineDelegate> s_delegate;
static NSArray<NSString*>* s_languages;
static CGSize s_viewport_size;
static CGSize s_screen_size;
static CGFloat s_scale = 1;
static double s_frames_per_second = 60;
static bool s_dark = false;
static bool s_app_is_active = true;

static NSString* ns_string(StringView string)
{
    return [[NSString alloc] initWithBytes:string.characters_without_null_termination() length:string.length() encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString* ns_string(Utf16String const& string)
{
    auto utf8 = string.to_utf8();
    return ns_string(utf8.bytes_as_string_view());
}

static NSString* ns_string(String const& string)
{
    return ns_string(string.bytes_as_string_view());
}

static NSString* ns_string(URL::URL const& url)
{
    return ns_string(url.serialize());
}

static ByteString byte_string(NSString* string)
{
    auto const* characters = string.UTF8String;
    return characters ? ByteString { characters } : ByteString {};
}

static Utf16String utf16_string(NSString* string)
{
    auto utf8 = byte_string(string);
    return Utf16String::from_utf8_with_replacement_character(utf8.view());
}

static void on_ui(void (^block)(id<EngineDelegate>))
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (id<EngineDelegate> delegate = s_delegate)
            block(delegate);
    });
}

static NonnullRefPtr<Core::WeakEventLoopReference>* s_event_loop;

// Runs the function on the thread of the engine. What comes before the engine is up is dropped.
static void on_engine(Function<void()> function)
{
    auto* event_loop = __atomic_load_n(&s_event_loop, __ATOMIC_ACQUIRE);
    if (event_loop)
        (*event_loop)->deferred_invoke(move(function));
}

namespace {

class Tab;

struct Tabs {
    AK_ALLOC_WITH_KMALLOC;

    HashMap<u64, NonnullOwnPtr<Tab>> tabs;
    u64 shown_tab { 0 };
    RefPtr<Core::Timer> discard_timer;
};

// Every tab with a page takes a part of the memory and address space that the app has, which is little on a phone. The
// others are loaded again once they are shown.
constexpr size_t most_hidden_tabs_with_page = 3;
void discard_hidden_tabs(size_t most_to_keep = most_hidden_tabs_with_page);

Tabs& tabs()
{
    static NeverDestroyed<Tabs> tabs;
    return *tabs;
}

Core::AnonymousBuffer theme()
{
    auto path = LexicalPath::join(WebView::s_ladybird_resource_root, "themes"sv, s_dark ? "Dark.ini"sv : "Default.ini"sv);
    auto theme = Gfx::load_system_theme(path.string());
    if (theme.is_error()) {
        warnln("Could not load the theme {}: {}", path, theme.error());
        return {};
    }
    return theme.release_value();
}

Web::DevicePixelSize pixels(CGSize size)
{
    return { max(1, static_cast<int>(size.width)), max(1, static_cast<int>(size.height)) };
}

class Tab final : public WebView::ViewImplementation {
    AK_ALLOC_WITH_KMALLOC;

public:
    static ErrorOr<Tab*> open(WebView::IsPrivate is_private, bool activate, Optional<WebView::CanonicalTraversable&> traversable = {})
    {
        auto tab = adopt_own(*new Tab(is_private));
        TRY(tab->initialize_tab(activate && s_app_is_active ? Web::HTML::VisibilityState::Visible : Web::HTML::VisibilityState::Hidden, traversable));
        tab->set_display_metadata(1, s_frames_per_second, {});
        tab->handle_resize();
        auto* tab_pointer = tab.ptr();
        auto tab_id = tab->view_id();
        tabs().tabs.set(tab_id, move(tab));
        on_ui(^(id<EngineDelegate> delegate) { [delegate tabDidOpen:tab_id activate:activate]; });
        tab_pointer->report_state();
        discard_hidden_tabs();
        return tab_pointer;
    }

    void close_soon()
    {
        Core::deferred_invoke([tab_id = view_id()] {
            if (tabs().tabs.remove(tab_id))
                on_ui(^(id<EngineDelegate> delegate) { [delegate tabDidClose:tab_id]; });
        });
    }

    void set_shown(bool shown)
    {
        set_current_tab_of_window(shown);
        set_system_visibility_state(shown && s_app_is_active ? Web::HTML::VisibilityState::Visible : Web::HTML::VisibilityState::Hidden);
        set_has_system_focus(shown && s_app_is_active);
        if (shown) {
            m_last_shown = MonotonicTime::now();
            present();
        }
    }

    MonotonicTime last_shown() const { return m_last_shown; }

    void resize()
    {
        set_window_size(viewport_size().to_type<int>());
        update_screen_rects();
        handle_resize();
    }

    void change_theme()
    {
        update_system_theme(theme());
        preferred_color_scheme_changed();
        update_interface_color_scheme();
    }

    void report_state()
    {
        auto* state = [EngineTabState new];
        state.url = ns_string(displayed_url());
        state.title = ns_string(title());
        state.loading = is_loading();
        state.canGoBack = can_navigate_back();
        state.canGoForward = can_navigate_forward();
        auto tab_id = view_id();
        on_ui(^(id<EngineDelegate> delegate) { [delegate tab:tab_id didChangeState:state]; });
    }

    void send_mouse(Web::MouseEvent::Type type, CGPoint point, Web::UIEvents::MouseButton button, bool button_is_down, int click_count = 0)
    {
        Web::MouseEvent event {};
        event.type = type;
        event.position = { static_cast<int>(point.x), static_cast<int>(point.y) };
        event.screen_position = event.position;
        event.button = button;
        event.buttons = button_is_down ? button : Web::UIEvents::MouseButton::None;
        event.click_count = click_count;
        enqueue_input_event(move(event));
    }

    void scroll(CGPoint point, CGPoint delta, EngineScrollPhase phase)
    {
        Web::MouseEvent event {};
        event.type = Web::MouseEvent::Type::MouseWheel;
        event.position = { static_cast<int>(point.x), static_cast<int>(point.y) };
        event.screen_position = event.position;
        event.wheel_delta_x = delta.x;
        event.wheel_delta_y = delta.y;
        event.wheel_delta_precision = Web::WheelDeltaPrecision::Precise;
        event.wheel_tick_120ths_x = Web::wheel_tick_120ths_from_pixel_delta(delta.x, event.wheel_delta_precision);
        event.wheel_tick_120ths_y = Web::wheel_tick_120ths_from_pixel_delta(delta.y, event.wheel_delta_precision);
        switch (phase) {
        case EngineScrollOngoing:
            event.scroll_gesture_phase = Web::ScrollGesturePhase::Ongoing;
            break;
        case EngineScrollMomentum:
            event.scroll_gesture_phase = Web::ScrollGesturePhase::Momentum;
            break;
        case EngineScrollEnded:
            event.scroll_gesture_phase = Web::ScrollGesturePhase::Ended;
            break;
        }
        enqueue_input_event(move(event));
    }

    void pinch(CGPoint point, double scale_delta, bool continues)
    {
        Web::PinchEvent event {};
        event.position = { static_cast<int>(point.x), static_cast<int>(point.y) };
        event.scale_delta = scale_delta;
        event.continues_gesture = continues;
        enqueue_input_event(move(event));
    }

    void press_key(Web::UIEvents::KeyCode key, u32 code_point, bool inserts_text, Web::UIEvents::KeyModifier modifiers = Web::UIEvents::Mod_None)
    {
        for (auto type : { Web::KeyEvent::Type::KeyDown, Web::KeyEvent::Type::KeyUp }) {
            Web::KeyEvent event {};
            event.type = type;
            event.key = key;
            event.unmodified_key = key;
            event.modifiers = modifiers;
            event.code_point = code_point;
            event.should_insert_text = inserts_text;
            enqueue_input_event(move(event));
        }
    }

    void insert_text(NSString* text)
    {
        // A letter or digit that is typed is a key that pages listen to. Anything else, such as a word that the keyboard
        // completed, is text without one.
        if (text.length == 1) {
            auto character = [text characterAtIndex:0];
            if (is_ascii_alpha(character)) {
                auto upper = to_ascii_uppercase(static_cast<u32>(character));
                press_key(static_cast<Web::UIEvents::KeyCode>(upper), character, true, is_ascii_upper_alpha(character) ? Web::UIEvents::Mod_Shift : Web::UIEvents::Mod_None);
                return;
            }
            if (is_ascii_digit(character)) {
                press_key(static_cast<Web::UIEvents::KeyCode>(character), character, true);
                return;
            }
            if (character == ' ') {
                press_key(Web::UIEvents::Key_Space, ' ', true);
                return;
            }
        }
        commit_text_from_input_method(utf16_string(text));
    }

private:
    explicit Tab(WebView::IsPrivate is_private)
        : ViewImplementation(is_private)
    {
        m_device_pixel_ratio = s_scale;
        m_maximum_frames_per_second = s_frames_per_second;
        m_window_size = viewport_size().to_type<int>();
        set_page_background_color_to_system_canvas(s_dark);

        on_new_web_view = [is_private](Web::HTML::ActivateTab activate, auto const&, WebView::CanonicalTraversable& traversable) -> String {
            auto tab = Tab::open(is_private, activate == Web::HTML::ActivateTab::Yes, traversable);
            if (tab.is_error()) {
                warnln("Could not open a tab: {}", tab.error());
                return {};
            }
            return tab.value()->handle();
        };
        on_activate_tab = [this] {
            on_ui(^(id<EngineDelegate> delegate) { [delegate tabDidOpen:view_id() activate:YES]; });
        };
        on_close = [this] { close_soon(); };
        on_ready_to_paint = [this] { present(); };
        on_title_change = [this](auto const&) { report_state(); };
        on_url_change = [this](auto const&) { report_state(); };
        on_loading_state_change = [this](bool) { report_state(); };
        on_input_method_state_change = [this] { report_keyboard(); };
        on_web_content_crashed = [this](auto) {
            // NB: This may be for a lack of memory.
            discard_hidden_tabs(1);
            on_ui(^(id<EngineDelegate> delegate) { [delegate tabDidCrash:view_id()]; });
        };

        on_request_alert = [this](URL::Origin const& origin, Utf16String const& message) {
            request_dialog(EngineDialogAlert, ns_string(origin.serialize()), message, {}, [](Tab& tab, bool, NSString*) { tab.alert_closed(); });
        };
        on_request_confirm = [this](URL::Origin const& origin, Utf16String const& message) {
            request_dialog(EngineDialogConfirm, ns_string(origin.serialize()), message, {}, [](Tab& tab, bool accepted, NSString*) { tab.confirm_closed(accepted); });
        };
        on_request_prompt = [this](URL::Origin const& origin, Utf16String const& message, Utf16String const& default_text) {
            request_dialog(EngineDialogPrompt, ns_string(origin.serialize()), message, default_text, [](Tab& tab, bool accepted, NSString* text) {
                if (accepted)
                    tab.prompt_closed(utf16_string(text ?: @""));
                else
                    tab.prompt_closed({});
            });
        };
        on_request_before_unload = [this](String const& source, Function<void(bool)> on_complete) {
            auto shared = make_ref_counted<Answer<bool>>(move(on_complete));
            request_dialog(EngineDialogBeforeUnload, ns_string(source.bytes_as_string_view()), {}, {}, [shared](Tab&, bool accepted, NSString*) { shared->answer(accepted); });
        };
        on_request_authentication = [this](AuthenticationRequestId request_id, URL::URL const& url, auto) {
            auto tab_id = view_id();
            auto* host = url.host().has_value() ? ns_string(url.serialized_host()) : @"";
            on_ui(^(id<EngineDelegate> delegate) {
                [delegate tab:tab_id didRequestCredentialsForHost:host completion:^(NSString* user, NSString* password) {
                    on_engine([tab_id, request_id, user, password] {
                        with(tab_id, [&](Tab& tab) {
                            if (user)
                                tab.authentication_closed(request_id, WebView::AuthenticationStore::Credentials { byte_string(user), byte_string(password ?: @"") });
                            else
                                tab.authentication_closed(request_id, {});
                        });
                    });
                }];
            });
        };
        on_request_permission = [this](WebView::PermissionPromptRequest const& request, WebView::PermissionPromptCallback callback) {
            auto shared = make_ref_counted<Answer<Web::Permissions::PromptOutcome>>(move(callback));
            auto tab_id = view_id();
            auto* name = ns_string(Web::Permissions::to_string(request.name));
            auto* origin = ns_string(request.top_level_origin.serialize());
            did_show_permission_prompt(request);
            auto* raw = &shared.leak_ref();
            on_ui(^(id<EngineDelegate> delegate) {
                [delegate tab:tab_id didRequestPermission:name origin:origin completion:^(BOOL allowed) {
                    on_engine([raw, allowed] {
                        adopt_ref(*raw)->answer(allowed ? Web::Permissions::PromptOutcome::AllowOnce : Web::Permissions::PromptOutcome::Block);
                    });
                }];
            });
        };
        on_request_select_dropdown = [this](Gfx::IntRect rect, float, Vector<Web::HTML::SelectItem> items) {
            auto* options = [NSMutableArray<EngineSelectItem*> new];
            auto add = [&](Web::HTML::SelectItemOption const& option, bool in_group) {
                auto* item = [EngineSelectItem new];
                item.identifier = option.id;
                item.label = in_group ? [@"  " stringByAppendingString:ns_string(option.label)] : ns_string(option.label);
                item.selected = option.selected;
                item.disabled = option.disabled;
                [options addObject:item];
            };
            for (auto const& item : items) {
                item.visit(
                    [&](Web::HTML::SelectItemOption const& option) { add(option, false); },
                    [&](Web::HTML::SelectItemOptionGroup const& group) {
                        auto* title = [EngineSelectItem new];
                        title.label = ns_string(group.label);
                        title.disabled = YES;
                        [options addObject:title];
                        for (auto const& option : group.items)
                            add(option, true);
                    },
                    [](auto const&) {});
            }
            auto tab_id = view_id();
            auto cg_rect = CGRectMake(rect.x(), rect.y(), rect.width(), rect.height());
            on_ui(^(id<EngineDelegate> delegate) {
                [delegate tab:tab_id didRequestSelection:options atRect:cg_rect completion:^(NSNumber* identifier) {
                    on_engine([tab_id, identifier] {
                        with(tab_id, [&](Tab& tab) {
                            tab.select_dropdown_closed(identifier ? Optional<u32> { identifier.unsignedIntValue } : Optional<u32> {});
                        });
                    });
                }];
            });
        };
        on_request_file_picker = [this](auto const&, Web::HTML::AllowMultipleFiles multiple) {
            auto tab_id = view_id();
            BOOL allows_multiple = multiple == Web::HTML::AllowMultipleFiles::Yes;
            on_ui(^(id<EngineDelegate> delegate) {
                [delegate tab:tab_id didRequestFilesAllowingMultiple:allows_multiple completion:^(NSArray<NSURL*>* urls) {
                    on_engine([tab_id, urls] {
                        with(tab_id, [&](Tab& tab) { tab.file_picker_closed(open_files(urls)); });
                    });
                }];
            });
        };
        // NB: Without a picker for these, the page keeps the value it has.
        on_request_color_picker = [this](u64 picker_id, auto) { color_picker_update(picker_id, {}, Web::HTML::ColorPickerUpdateState::Closed); };
        on_request_date_picker = [this](auto const&, auto const&, auto const&, auto const&) { date_picker_closed({}); };

        // The view is the whole screen of the page, so it only tells the page that it is in fullscreen.
        on_fullscreen_window = [this] { set_is_fullscreen(Web::ViewportIsFullscreen::Yes); };
        on_exit_fullscreen_window = [this] { set_is_fullscreen(Web::ViewportIsFullscreen::No); };
    }

    template<typename T>
    struct Answer : public AtomicRefCounted<Answer<T>> {
        AK_ALLOC_WITH_KMALLOC;

        explicit Answer(Function<void(T)> callback)
            : callback(move(callback))
        {
        }

        void answer(T value)
        {
            if (auto function = move(callback))
                function(value);
        }

        Function<void(T)> callback;
    };

public:
    template<typename Callback>
    static void with(u64 tab_id, Callback callback)
    {
        if (auto tab = tabs().tabs.get(tab_id); tab.has_value())
            callback(**tab);
    }

private:
    MonotonicTime m_last_shown { MonotonicTime::now() };

    static Vector<Web::HTML::SelectedFile> open_files(NSArray<NSURL*>* urls)
    {
        Vector<Web::HTML::SelectedFile> files;
        for (NSURL* url in urls) {
            auto fd = Core::System::open(byte_string(url.path), O_RDONLY | O_CLOEXEC);
            if (fd.is_error()) {
                warnln("Could not open a selected file: {}", fd.error());
                continue;
            }
            files.append({ utf16_string(url.lastPathComponent), IPC::File::adopt_fd(fd.release_value()) });
        }
        return files;
    }

    void request_dialog(EngineDialogKind kind, NSString* origin, Utf16String const& message, Optional<Utf16String> const& default_text, Function<void(Tab&, bool, NSString*)> on_answer)
    {
        auto tab_id = view_id();
        m_on_dialog_answer = move(on_answer);
        auto* text = ns_string(message);
        auto* default_string = default_text.has_value() ? ns_string(*default_text) : nil;
        on_ui(^(id<EngineDelegate> delegate) {
            [delegate tab:tab_id didRequestDialog:kind origin:origin message:text defaultText:default_string completion:^(BOOL accepted, NSString* answer) {
                on_engine([tab_id, accepted, answer] {
                    with(tab_id, [&](Tab& tab) {
                        if (auto on_answer = move(tab.m_on_dialog_answer))
                            on_answer(tab, accepted, answer);
                    });
                });
            }];
        });
    }

    void report_keyboard()
    {
        auto const& state = input_method_state();
        auto keyboard = EngineKeyboardNone;
        if (state.is_enabled) {
            switch (state.input_mode) {
            case Web::HTML::InputMode::None:
                keyboard = EngineKeyboardNone;
                break;
            case Web::HTML::InputMode::Text:
                keyboard = EngineKeyboardText;
                break;
            case Web::HTML::InputMode::Telephone:
                keyboard = EngineKeyboardTelephone;
                break;
            case Web::HTML::InputMode::URL:
                keyboard = EngineKeyboardURL;
                break;
            case Web::HTML::InputMode::Email:
                keyboard = EngineKeyboardEmail;
                break;
            case Web::HTML::InputMode::Numeric:
                keyboard = EngineKeyboardNumeric;
                break;
            case Web::HTML::InputMode::Decimal:
                keyboard = EngineKeyboardDecimal;
                break;
            case Web::HTML::InputMode::Search:
                keyboard = EngineKeyboardSearch;
                break;
            }
        }
        CGFloat caret_bottom = 0;
        if (state.caret_rect.has_value())
            caret_bottom = state.caret_rect->bottom().value();
        BOOL secure = state.is_sensitive;
        auto tab_id = view_id();
        on_ui(^(id<EngineDelegate> delegate) { [delegate tab:tab_id didRequestKeyboard:keyboard secure:secure caretBottom:caret_bottom]; });
    }

    struct ReleasedBackingStore {
        Web::PageId page_id;
        i32 bitmap_id;
    };

    void present()
    {
        auto frame = backing_stores().displayed_frame();
        if (!frame.has_value() || !frame->shared_image_buffer || tabs().shown_tab != view_id())
            return release(move(m_released_backing_stores));

        id surface = (__bridge id)frame->shared_image_buffer->iosurface_handle().core_foundation_pointer();
        auto size = CGSizeMake(frame->size.width(), frame->size.height());
        auto tab_id = view_id();
        auto* released = new Vector<ReleasedBackingStore>(move(m_released_backing_stores));
        dispatch_block_t done = ^{
            on_engine([tab_id, released] {
                auto backing_stores = adopt_own(*released);
                with(tab_id, [&](Tab& tab) { tab.release(move(*backing_stores)); });
            });
        };
        dispatch_async(dispatch_get_main_queue(), ^{
            [s_delegate tab:tab_id didPresentSurface:surface pixelSize:size done:done];
        });
    }

    void release(Vector<ReleasedBackingStore> backing_stores)
    {
        if (!has_traversable())
            return;
        for (auto const& backing_store : backing_stores) {
            if (page().id() == backing_store.page_id)
                ViewImplementation::release_backing_store(backing_store.bitmap_id);
        }
    }

    // ^ViewImplementation
    // NB: The screen still shows the backing store until the next one is on it, which present() waits for.
    virtual void release_backing_store(i32 bitmap_id) override
    {
        if (bitmap_id < 0)
            return;
        m_released_backing_stores.append({ page().id(), bitmap_id });
        if (tabs().shown_tab != view_id())
            release(move(m_released_backing_stores));
    }

    virtual Core::AnonymousBuffer system_theme() override { return theme(); }
    virtual Optional<ScreenRects> screen_rects() const override
    {
        Web::DevicePixelRect rect { {}, pixels(s_screen_size) };
        return ScreenRects { .rects = { rect }, .available_rects = { rect }, .main_screen_index = 0 };
    }
    virtual Web::DevicePixelSize viewport_size() const override { return pixels(s_viewport_size); }
    virtual Gfx::IntPoint to_content_position(Gfx::IntPoint position) const override { return position; }
    virtual Gfx::IntPoint to_widget_position(Gfx::IntPoint position) const override { return position; }
    virtual void did_change_state() override { report_state(); }
    virtual void did_request_context_menu(WebView::ContextMenuRequest request) override
    {
        auto tab_id = view_id();
        auto point = CGPointMake(request.widget_position.x(), request.widget_position.y());
        auto* link = request.link_url.has_value() ? ns_string(*request.link_url) : nil;
        auto* image = request.resource_url.has_value() ? ns_string(*request.resource_url) : nil;
        auto* text = request.selected_text.has_value() ? ns_string(request.selected_text->bytes_as_string_view()) : nil;
        BOOL editable = request.is_editable;
        on_ui(^(id<EngineDelegate> delegate) { [delegate tab:tab_id didRequestMenuAtPoint:point link:link image:image selectedText:text editable:editable]; });
    }

    Vector<ReleasedBackingStore> m_released_backing_stores;
    Function<void(Tab&, bool, NSString*)> m_on_dialog_answer;
};

class Application final : public WebView::Application {
    WEB_VIEW_APPLICATION(Application)

private:
    Application() = default;

    // NB: iOS runs one copy of an app at a time, so there is no other browser to look for.
    virtual bool should_coordinate_browser_process() const override { return false; }
    virtual bool should_use_os_geolocation() const override { return false; }

    virtual Optional<WebView::ViewImplementation&> active_web_view() const override
    {
        if (auto tab = tabs().tabs.get(tabs().shown_tab); tab.has_value())
            return **tab;
        return {};
    }

    virtual Optional<WebView::ViewImplementation&> open_blank_new_tab(Web::HTML::ActivateTab activate, WebView::ViewImplementation const* source, MayBePrivate) const override
    {
        auto tab = Tab::open(source ? source->is_private() : WebView::IsPrivate::No, activate == Web::HTML::ActivateTab::Yes);
        if (tab.is_error()) {
            warnln("Could not open a tab: {}", tab.error());
            return {};
        }
        return *tab.value();
    }

    virtual void open_url_in_new_window(URL::URL const& url, WebView::IsPrivate) override
    {
        open_url_in_new_tab(url, Web::HTML::ActivateTab::Yes);
    }

    virtual void open_navigation_in_new_window(WebView::WebContentPage::NavigationFromPage navigation, WebView::IsPrivate) override
    {
        open_navigation_in_new_tab(move(navigation), Web::HTML::ActivateTab::Yes);
    }

    virtual Web::CSS::PreferredColorScheme interface_color_scheme() const override
    {
        return s_dark ? Web::CSS::PreferredColorScheme::Dark : Web::CSS::PreferredColorScheme::Light;
    }

    virtual Vector<String> platform_preferred_languages() const override
    {
        Vector<String> languages;
        for (NSString* language in s_languages) {
            if (auto string = String::from_byte_string(byte_string(language)); !string.is_error())
                languages.append(string.release_value());
        }
        return languages;
    }

    virtual ErrorOr<ByteString> default_download_directory() const override
    {
        return byte_string(NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject);
    }

    virtual void display_download_confirmation_dialog(StringView name, LexicalPath const& path) const override
    {
        auto* ns_name = ns_string(name);
        auto* ns_path = ns_string(path.string().view());
        on_ui(^(id<EngineDelegate> delegate) { [delegate didFinishDownload:ns_name path:ns_path]; });
    }

    virtual void display_error_dialog(StringView message) const override
    {
        auto* text = ns_string(message);
        on_ui(^(id<EngineDelegate> delegate) { [delegate showError:text]; });
    }

    virtual void set_clipboard_text(String text, ClipboardType type) override
    {
        auto* string = ns_string(text.bytes_as_string_view());
        WebView::Application::set_clipboard_text(move(text), type);
        on_ui(^(id<EngineDelegate> delegate) { [delegate setPasteboardText:string]; });
    }

    virtual void insert_clipboard_item(Web::Clipboard::SystemClipboardItem item) override
    {
        WebView::Application::insert_clipboard_item(move(item));
        auto* string = ns_string(clipboard_text(ClipboardType::Text));
        on_ui(^(id<EngineDelegate> delegate) { [delegate setPasteboardText:string]; });
    }
};

void discard_hidden_tabs(size_t most_to_keep)
{
    Vector<Tab*> hidden;
    for (auto& tab : tabs().tabs) {
        if (tab.key != tabs().shown_tab && !tab.value->is_discarded())
            hidden.append(tab.value.ptr());
    }
    if (hidden.size() <= most_to_keep)
        return;
    quick_sort(hidden, [](auto* a, auto* b) { return a->last_shown() < b->last_shown(); });
    for (size_t i = 0; i < hidden.size() - most_to_keep; ++i)
        hidden[i]->discard_for_extension([] { });

    // Some cannot be discarded for now, such as those that still load or play sound.
    if (!tabs().discard_timer)
        tabs().discard_timer = Core::Timer::create_single_shot(AK::Duration::from_seconds(5), [] { discard_hidden_tabs(); });
    tabs().discard_timer->restart();
}

ErrorOr<void> run_engine()
{
    // Each decoded image is shared memory with a file descriptor of its own.
    if (auto result = Core::System::set_resource_limits(RLIMIT_NOFILE, 10240); result.is_error())
        warnln("Unable to increase open file limit: {}", result.error());
    MUST(Core::System::signal(SIGPIPE, SIG_IGN));

    auto* bundle_path = NSBundle.mainBundle.bundlePath;
    setenv("LADYBIRD_IOS_BUNDLE_PATH", bundle_path.fileSystemRepresentation, 1);
    // NB: Shared memory is made of files in this directory, so this comes before anything else of the engine.
    setenv("TMPDIR", NSTemporaryDirectory().fileSystemRepresentation, 1);
    auto* copies = [NSTemporaryDirectory() stringByAppendingPathComponent:@"helpers"];
    [NSFileManager.defaultManager removeItemAtPath:copies error:nil];
    // NB: The signals about helpers that ended go to this thread.
    ladybird_set_helper_directories([bundle_path stringByAppendingPathComponent:@"Frameworks"].fileSystemRepresentation, copies.fileSystemRepresentation);

    static Vector<ByteString> strings;
    strings.append("Ladybird");
    for (NSString* argument in [NSUserDefaults.standardUserDefaults stringArrayForKey:@"EngineArguments"])
        strings.append(byte_string(argument));
    static Vector<char*> argv;
    static Vector<StringView> views;
    for (auto const& string : strings) {
        argv.append(const_cast<char*>(string.characters()));
        views.append(string);
    }
    argv.append(nullptr);

    auto app = TRY(Application::create(Main::Arguments { static_cast<int>(strings.size()), argv.data(), views.span() }));

    auto* event_loop = new NonnullRefPtr<Core::WeakEventLoopReference>(Core::EventLoop::current_weak());
    __atomic_store_n(&s_event_loop, event_loop, __ATOMIC_RELEASE);
    on_ui(^(id<EngineDelegate> delegate) { [delegate engineDidStart]; });

    TRY(app->execute());
    return {};
}

void* engine_thread(void*)
{
    pthread_setname_np("Ladybird");
    @autoreleasepool {
        if (auto result = run_engine(); result.is_error()) {
            auto message = ByteString::formatted("{}", result.error());
            warnln("The engine could not start: {}", message);
            auto* text = ns_string(message.view());
            on_ui(^(id<EngineDelegate> delegate) { [delegate engineDidFailWithMessage:text]; });
        }
    }
    return nullptr;
}

Optional<URL::URL> url_for_address(NSString* address)
{
    return WebView::sanitize_url(byte_string(address), WebView::Application::settings().search_engine_settings().engine);
}

}

static void with_tab(TabID tab, Function<void(Tab&)> callback)
{
    on_engine([tab, callback = move(callback)] { Tab::with(tab, [&](Tab& tab) { callback(tab); }); });
}

@implementation Engine

+ (void)startWithDelegate:(id<EngineDelegate>)delegate viewportSize:(CGSize)size scale:(CGFloat)scale framesPerSecond:(double)fps screenSize:(CGSize)screenSize languages:(NSArray<NSString*>*)languages
{
    s_delegate = delegate;
    s_viewport_size = size;
    s_scale = scale;
    s_frames_per_second = fps;
    s_screen_size = screenSize;
    s_languages = [languages copy];

    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, 8 * MiB);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INTERACTIVE, 0);
    pthread_t thread;
    VERIFY(pthread_create(&thread, &attributes, engine_thread, nullptr) == 0);
    pthread_attr_destroy(&attributes);
}

+ (void)openTabWithAddress:(NSString*)address activate:(BOOL)activate
{
    on_engine([address, activate] {
        // A new tab with nothing in it yet does as well as another one.
        if (!address && activate) {
            for (auto& tab : tabs().tabs) {
                if (tab.value->url() != WebView::Application::settings().new_tab_page_url() || tab.value->can_navigate_back())
                    continue;
                on_ui(^(id<EngineDelegate> delegate) { [delegate tabDidOpen:tab.key activate:YES]; });
                return;
            }
        }

        auto tab = Tab::open(WebView::IsPrivate::No, activate);
        if (tab.is_error()) {
            auto* message = ns_string(MUST(String::formatted("{}", tab.error())));
            on_ui(^(id<EngineDelegate> delegate) { [delegate showError:message]; });
            return;
        }
        auto url = address ? url_for_address(address) : Optional<URL::URL> {};
        tab.value()->load_from_browser_ui(url.value_or(WebView::Application::settings().new_tab_page_url()));
    });
}

+ (void)closeTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) {
        // NB: There is no page to ask if it can be closed.
        if (tab.is_discarded())
            tab.close_soon();
        else
            tab.request_close();
    });
}

+ (void)showTab:(TabID)tab
{
    on_engine([tab] {
        auto previous = exchange(tabs().shown_tab, tab);
        if (previous != tab)
            Tab::with(previous, [](Tab& tab) { tab.set_shown(false); });
        Tab::with(tab, [](Tab& tab) { tab.set_shown(true); });
        discard_hidden_tabs();
    });
}

+ (void)didReceiveMemoryWarning
{
    on_engine([] { discard_hidden_tabs(0); });
}

+ (void)setAppActive:(BOOL)active
{
    on_engine([active] {
        s_app_is_active = active;
        Tab::with(tabs().shown_tab, [](Tab& tab) { tab.set_shown(true); });
    });
}

+ (void)setDark:(BOOL)dark
{
    on_engine([dark] {
        if (exchange(s_dark, dark) == dark)
            return;
        for (auto& tab : tabs().tabs)
            tab.value->change_theme();
    });
}

+ (void)load:(NSString*)address inTab:(TabID)tab
{
    with_tab(tab, [address](Tab& tab) {
        if (auto url = url_for_address(address); url.has_value())
            tab.load_from_browser_ui(*url);
    });
}

+ (void)reloadTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) { tab.reload(); });
}

+ (void)stopTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) { tab.stop_loading(); });
}

+ (void)goBackInTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) { tab.traverse_the_history_by_delta(-1); });
}

+ (void)goForwardInTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) { tab.traverse_the_history_by_delta(1); });
}

+ (void)resizeViewport:(CGSize)size
{
    on_engine([size] {
        if (CGSizeEqualToSize(size, s_viewport_size))
            return;
        s_viewport_size = size;
        for (auto& tab : tabs().tabs)
            tab.value->resize();
    });
}

+ (void)zoomTab:(TabID)tab step:(NSInteger)step
{
    with_tab(tab, [step](Tab& tab) {
        if (step > 0)
            tab.zoom_in();
        else if (step < 0)
            tab.zoom_out();
        else
            tab.reset_zoom();
    });
}

+ (void)tapTab:(TabID)tab at:(CGPoint)point count:(NSInteger)count
{
    with_tab(tab, [point, count](Tab& tab) {
        using Type = Web::MouseEvent::Type;
        using Button = Web::UIEvents::MouseButton;
        tab.send_mouse(Type::MouseMove, point, Button::None, false);
        tab.send_mouse(Type::MouseDown, point, Button::Primary, true, static_cast<int>(count));
        tab.send_mouse(Type::MouseUp, point, Button::Primary, false, static_cast<int>(count));
    });
}

+ (void)longPressTab:(TabID)tab at:(CGPoint)point
{
    with_tab(tab, [point](Tab& tab) {
        using Type = Web::MouseEvent::Type;
        using Button = Web::UIEvents::MouseButton;
        tab.send_mouse(Type::MouseMove, point, Button::None, false);
        tab.send_mouse(Type::MouseDown, point, Button::Secondary, true, 1);
        tab.send_mouse(Type::MouseUp, point, Button::Secondary, false, 1);
    });
}

+ (void)pressTab:(TabID)tab at:(CGPoint)point phase:(NSInteger)phase
{
    with_tab(tab, [point, phase](Tab& tab) {
        using Type = Web::MouseEvent::Type;
        using Button = Web::UIEvents::MouseButton;
        if (phase == 0) {
            tab.send_mouse(Type::MouseMove, point, Button::None, false);
            tab.send_mouse(Type::MouseDown, point, Button::Primary, true, 1);
        } else if (phase == 1) {
            Web::MouseEvent event {};
            tab.send_mouse(Type::MouseMove, point, Button::Primary, true);
        } else {
            tab.send_mouse(Type::MouseUp, point, Button::Primary, false, 1);
        }
    });
}

+ (void)scrollTab:(TabID)tab at:(CGPoint)point delta:(CGPoint)delta phase:(EngineScrollPhase)phase
{
    with_tab(tab, [point, delta, phase](Tab& tab) { tab.scroll(point, delta, phase); });
}

+ (void)pinchTab:(TabID)tab at:(CGPoint)point scaleDelta:(double)delta continues:(BOOL)continues
{
    with_tab(tab, [point, delta, continues](Tab& tab) { tab.pinch(point, delta, continues); });
}

+ (void)insertText:(NSString*)text inTab:(TabID)tab
{
    with_tab(tab, [text](Tab& tab) { tab.insert_text(text); });
}

+ (void)setMarkedText:(NSString*)text inTab:(TabID)tab
{
    with_tab(tab, [text](Tab& tab) { tab.set_marked_text_from_input_method(utf16_string(text)); });
}

+ (void)pressKey:(EngineKey)key shift:(BOOL)shift inTab:(TabID)tab
{
    with_tab(tab, [key, shift](Tab& tab) {
        auto modifiers = shift ? Web::UIEvents::Mod_Shift : Web::UIEvents::Mod_None;
        switch (key) {
        case EngineKeyReturn:
            return tab.press_key(Web::UIEvents::Key_Return, '\n', true, modifiers);
        case EngineKeyBackspace:
            return tab.press_key(Web::UIEvents::Key_Backspace, 0, false, modifiers);
        case EngineKeyTab:
            return tab.press_key(Web::UIEvents::Key_Tab, 0, false, modifiers);
        case EngineKeyEscape:
            return tab.press_key(Web::UIEvents::Key_Escape, 0, false, modifiers);
        case EngineKeyLeft:
            return tab.press_key(Web::UIEvents::Key_Left, 0, false, modifiers);
        case EngineKeyRight:
            return tab.press_key(Web::UIEvents::Key_Right, 0, false, modifiers);
        case EngineKeyUp:
            return tab.press_key(Web::UIEvents::Key_Up, 0, false, modifiers);
        case EngineKeyDown:
            return tab.press_key(Web::UIEvents::Key_Down, 0, false, modifiers);
        }
    });
}

+ (void)copyInTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) { tab.copy_selection(); });
}

+ (void)cutInTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) { tab.cut_selection(); });
}

+ (void)selectAllInTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) { tab.select_all(); });
}

+ (void)findInTab:(TabID)tab text:(NSString*)text
{
    with_tab(tab, [text](Tab& tab) { tab.find_in_page(utf16_string(text)); });
}

+ (void)findNextInTab:(TabID)tab forward:(BOOL)forward
{
    with_tab(tab, [forward](Tab& tab) {
        if (forward)
            tab.find_in_page_next_match();
        else
            tab.find_in_page_previous_match();
    });
}

+ (void)endFindInTab:(TabID)tab
{
    with_tab(tab, [](Tab& tab) { tab.find_in_page_end(); });
}

@end

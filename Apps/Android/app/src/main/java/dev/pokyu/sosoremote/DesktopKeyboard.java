package dev.pokyu.sosoremote;

import android.text.Editable;
import android.text.InputType;
import android.view.KeyEvent;
import android.view.View;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import java.util.HashMap;
import java.util.List;
import java.util.function.Consumer;

/** The desktop itself is the IME target. Pre-edit stays on this phone. */
final class DesktopKeyboard {
    private final Consumer<List<DesktopInput>> output;
    private record PhysicalKey(int device,int key) {}
    private record Press(long since,int remote) {}
    private final HashMap<PhysicalKey,Press> pressed = new HashMap<>();
    private Editor editor;
    private final Runnable rejected;

    DesktopKeyboard(Consumer<List<DesktopInput>> output,Runnable rejected) {
        this.output = output;
        this.rejected = rejected;
    }

    BaseInputConnection open(View view,EditorInfo info) {
        // Replacing an IME connection must not swallow a physical key-up.
        discardEditor();
        info.inputType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE;
        // English keyboards otherwise buffer a whole word until the next
        // space. Leave candidate-based input methods free to compose.
        var ime = view.getContext().getSystemService(android.view.inputmethod.InputMethodManager.class);
        var subtype = ime.getCurrentInputMethodSubtype();
        if (subtype!=null) {
            String tag = subtype.getLanguageTag();
            if (tag.isEmpty()) tag = subtype.getLocale().replace('_','-');
            if (java.util.Locale.forLanguageTag(tag).getLanguage().equals("en"))
                info.inputType |= InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;
        }
        info.imeOptions = EditorInfo.IME_ACTION_NONE | EditorInfo.IME_FLAG_NO_EXTRACT_UI |
                EditorInfo.IME_FLAG_NO_FULLSCREEN | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING;
        info.initialSelStart = info.initialSelEnd = 0;
        editor = new Editor(view);
        return editor;
    }

    // A queued IME callback must never apply to another field, even if a new
    // connection has already opened when the callback finally arrives.
    private void discardEditor() {
        Editor previous = editor;
        editor = null;
        if (previous != null) previous.discard();
    }
    void moveInsertionPoint(View target) {
        if (editor==null) return;
        discardEditor();
        target.getContext().getSystemService(android.view.inputmethod.InputMethodManager.class).restartInput(target);
    }
    void cancel() {
        discardEditor();
        pressed.clear();
    }

    private void text(CharSequence value) {
        if (value == null || value.length()==0) return;
        var input = value.length()>1024 ? List.<DesktopInput>of() : DesktopInput.text(value.toString());
        if (input.isEmpty()) rejected.run();
        else output.accept(input);
    }

    private final class Editor extends BaseInputConnection {
        final View target;
        Editor(View target) { super(target,true); this.target=target; }
        void discard() {
            Editable buffer = getEditable();
            if (buffer == null) return;
            removeComposingSpans(buffer);
            buffer.clear();
            android.text.Selection.setSelection(buffer,0);
        }
        @Override public boolean commitText(CharSequence value,int position) {
            if (editor != this) return false;
            discard();
            text(value);
            return true;
        }
        @Override public boolean setComposingText(CharSequence value,int position) {
            return editor == this && value != null && value.length()<=1024 && super.setComposingText(value,position);
        }
        @Override public boolean finishComposingText() {
            if (editor != this) return false;
            String committed = getEditable().toString();
            discard();
            text(committed);
            return true;
        }
        @Override public boolean deleteSurroundingText(int before,int after) {
            if (editor != this) return false;
            if (getEditable().length()>0) return super.deleteSurroundingText(before,after);
            for (int i=0;i<Math.min(32,before);i++) output.accept(DesktopInput.tap(51,0));
            for (int i=0;i<Math.min(32,after);i++) output.accept(DesktopInput.tap(117,0));
            return true;
        }
        @Override public boolean deleteSurroundingTextInCodePoints(int before,int after) {
            if (editor != this) return false;
            if (getEditable().length()>0) return super.deleteSurroundingTextInCodePoints(before,after);
            return deleteSurroundingText(before,after);
        }
        @Override public boolean performEditorAction(int action) {
            if (editor != this) return false;
            moveInsertionPoint(target);
            output.accept(DesktopInput.tap(36,0));
            return true;
        }
        @Override public boolean sendKeyEvent(KeyEvent event) { return editor==this && handle(event,true); }
        @Override public void closeConnection() {
            discard();
            if (editor == this) editor = null;
            super.closeConnection();
        }
    }

    static int flags(int state) {
        state = KeyEvent.normalizeMetaState(state);
        return ((state & KeyEvent.META_META_ON)!=0 ? DesktopInput.COMMAND : 0) |
                ((state & KeyEvent.META_CTRL_ON)!=0 ? DesktopInput.CONTROL : 0) |
                ((state & KeyEvent.META_SHIFT_ON)!=0 ? DesktopInput.SHIFT : 0) |
                ((state & KeyEvent.META_ALT_ON)!=0 ? DesktopInput.OPTION : 0);
    }

    // Physical US layout key codes for Mac modifiers and keyboard shortcuts.
    private static final int[] LETTERS = {0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6};
    private static final int[] DIGITS = {29,18,19,20,21,23,22,26,28,25};
    private static final int[] FUNCTION = {122,120,99,118,96,97,98,100,101,109,103,111};
    private static int mac(int code) {
        if (code>=KeyEvent.KEYCODE_A && code<=KeyEvent.KEYCODE_Z) return LETTERS[code-KeyEvent.KEYCODE_A];
        if (code>=KeyEvent.KEYCODE_0 && code<=KeyEvent.KEYCODE_9) return DIGITS[code-KeyEvent.KEYCODE_0];
        if (code>=KeyEvent.KEYCODE_F1 && code<=KeyEvent.KEYCODE_F12) return FUNCTION[code-KeyEvent.KEYCODE_F1];
        return switch (code) {
            case KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> 36;
            case KeyEvent.KEYCODE_TAB -> 48;
            case KeyEvent.KEYCODE_SPACE -> 49;
            case KeyEvent.KEYCODE_DEL -> 51;
            case KeyEvent.KEYCODE_FORWARD_DEL -> 117;
            case KeyEvent.KEYCODE_ESCAPE -> 53;
            case KeyEvent.KEYCODE_DPAD_LEFT -> 123;
            case KeyEvent.KEYCODE_DPAD_RIGHT -> 124;
            case KeyEvent.KEYCODE_DPAD_DOWN -> 125;
            case KeyEvent.KEYCODE_DPAD_UP -> 126;
            case KeyEvent.KEYCODE_MOVE_HOME -> 115;
            case KeyEvent.KEYCODE_MOVE_END -> 119;
            case KeyEvent.KEYCODE_PAGE_UP -> 116;
            case KeyEvent.KEYCODE_PAGE_DOWN -> 121;
            case KeyEvent.KEYCODE_MINUS -> 27;
            case KeyEvent.KEYCODE_EQUALS -> 24;
            case KeyEvent.KEYCODE_LEFT_BRACKET -> 33;
            case KeyEvent.KEYCODE_RIGHT_BRACKET -> 30;
            case KeyEvent.KEYCODE_APOSTROPHE -> 39;
            case KeyEvent.KEYCODE_SEMICOLON -> 41;
            case KeyEvent.KEYCODE_BACKSLASH -> 42;
            case KeyEvent.KEYCODE_COMMA -> 43;
            case KeyEvent.KEYCODE_SLASH -> 44;
            case KeyEvent.KEYCODE_PERIOD -> 47;
            case KeyEvent.KEYCODE_GRAVE -> 50;
            default -> -1;
        };
    }

    boolean hardware(KeyEvent event) {
        return handle(event,(event.getFlags()&KeyEvent.FLAG_SOFT_KEYBOARD)!=0);
    }

    private boolean handle(KeyEvent event,boolean soft) {
        int id = event.getKeyCode(), code = mac(id), modifiers = flags(event.getMetaState());
        if (KeyEvent.isModifierKey(id)) return true;
        if (event.getAction() == KeyEvent.ACTION_MULTIPLE && event.getCharacters()!=null) {
            text(event.getCharacters());
            return true;
        }
        PhysicalKey source = new PhysicalKey(event.getDeviceId(),id);
        if (event.getAction() == KeyEvent.ACTION_UP) {
            Press key = soft ? null : pressed.remove(source);
            if (key != null && key.remote()>=0)
                output.accept(List.of(DesktopInput.key(false,key.remote(),modifiers,false)));
            return key != null || code>=0 || event.isPrintingKey();
        }
        if (event.getAction() != KeyEvent.ACTION_DOWN) return false;
        if (!soft) {
            // A key held through a pause or loss of focus may still auto-repeat.
            // Only forward repeats for the press that started in this session.
            if (event.getRepeatCount()>0) {
                Press key = pressed.get(source);
                if (key==null || key.since()!=event.getDownTime()) return true;
            } else if (code>=0 || event.isPrintingKey()) {
                pressed.put(source,new Press(event.getDownTime(),-1));
            }
        }
        if (editor != null && editor.getEditable().length()>0 && id == KeyEvent.KEYCODE_DEL) {
            Editable value = editor.getEditable();
            value.delete(Character.offsetByCodePoints(value,value.length(),-1),value.length());
            return true;
        }
        int unicode = event.getUnicodeChar();
        if ((modifiers & ~DesktopInput.SHIFT)==0 && unicode>=32 && Character.isValidCodePoint(unicode) &&
                !Character.isISOControl(unicode)) {
            text(new String(Character.toChars(unicode)));
            return true;
        }
        if (code<0) return false;
        // A hardware shortcut or navigation key may move the remote caret.
        // Never commit an unfinished local composition into the next field.
        if (editor != null && event.getRepeatCount()==0 &&
                (id!=KeyEvent.KEYCODE_DEL || modifiers!=0)) moveInsertionPoint(editor.target);
        if (soft) output.accept(DesktopInput.tap(code,modifiers));
        else {
            pressed.put(source,new Press(event.getDownTime(),code));
            output.accept(List.of(DesktopInput.key(true,code,modifiers,false)));
        }
        return true;
    }
}

package com.spokenmargins.speechhelper;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.speech.ModelDownloadListener;
import android.speech.RecognitionSupport;
import android.speech.RecognitionSupportCallback;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;
import android.util.Log;

/** Asks the emulator's on-device recognizer which languages it has and to download en-US, and logs the answers. Not part
 * of the app: a phone already has its language, and a new emulator image does not. */
public class Download extends Activity {
    private static final String TAG = "SMSpeech";

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        final SpeechRecognizer speech = SpeechRecognizer.createOnDeviceSpeechRecognizer(this);
        final Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "en-US");
        speech.checkRecognitionSupport(intent, getMainExecutor(), new RecognitionSupportCallback() {
            @Override
            public void onSupportResult(RecognitionSupport support) {
                Log.i(TAG, "installed=" + support.getInstalledOnDeviceLanguages()
                        + " pending=" + support.getPendingOnDeviceLanguages()
                        + " supported=" + support.getSupportedOnDeviceLanguages().contains("en-US"));
                if (support.getInstalledOnDeviceLanguages().contains("en-US")) {
                    Log.i(TAG, "READY");
                    return;
                }
                speech.triggerModelDownload(intent, getMainExecutor(), new ModelDownloadListener() {
                    @Override public void onProgress(int percent) { Log.i(TAG, "progress " + percent); }
                    @Override public void onSuccess() { Log.i(TAG, "success"); }
                    @Override public void onScheduled() { Log.i(TAG, "scheduled"); }
                    @Override public void onError(int error) { Log.i(TAG, "download error " + error); }
                });
            }

            @Override
            public void onError(int error) {
                Log.i(TAG, "support error " + error);
            }
        });
    }
}

#include "CJNIShim.h"
#include <jni.h>
#include <stdlib.h>

JNIEXPORT jbyteArray JNICALL Java_com_spokenmargins_bridge_NativeCore_call(
    JNIEnv *env, jclass owner, jstring method, jbyteArray input) {
    (void)owner;
    const char *name = (*env)->GetStringUTFChars(env, method, NULL);
    if (name == NULL) return NULL;
    jsize length = (*env)->GetArrayLength(env, input);
    jbyte *bytes = (*env)->GetByteArrayElements(env, input, NULL);
    if (bytes == NULL) {
        (*env)->ReleaseStringUTFChars(env, method, name);
        return NULL;
    }
    int32_t outLength = 0;
    uint8_t *out = sm_core_call(name, (const uint8_t *)bytes, (int32_t)length, &outLength);
    (*env)->ReleaseByteArrayElements(env, input, bytes, JNI_ABORT);
    (*env)->ReleaseStringUTFChars(env, method, name);
    jbyteArray reply = (*env)->NewByteArray(env, outLength);
    if (reply != NULL) (*env)->SetByteArrayRegion(env, reply, 0, outLength, (const jbyte *)out);
    free(out);
    return reply;
}

<script setup>
import { ref } from "vue";
import api from "@/api/client";
import { copyText } from "@/utils/clipboard";

/**
 * An SSH keypair, made with the server's own ssh-keygen and handed straight
 * back — nothing is written to the vault or kept after the response. Meant
 * for pasting straight into something like Coolify's "new private key" box:
 * generate, copy both halves, paste, done.
 */
const emit = defineEmits(["close"]);

const type = ref("ed25519");
const comment = ref("");
const running = ref(false);
const error = ref("");
const key = ref(null);
const copied = ref(null);

async function generate() {
  running.value = true;
  error.value = "";

  try {
    const { data } = await api.post("/utilities/ssh_keygen", {
      type: type.value,
      comment: comment.value.trim() || undefined,
    });
    key.value = data.ssh_key;
  } catch (e) {
    error.value = e.userMessage;
  } finally {
    running.value = false;
  }
}

async function copy(field, text) {
  copied.value = (await copyText(text)) ? field : null;
  setTimeout(() => {
    if (copied.value === field) copied.value = null;
  }, 2000);
}

function reset() {
  key.value = null;
  error.value = "";
}
</script>

<template>
  <div>
    <button
      type="button"
      class="mb-4 text-body-sm font-medium text-gray-500 transition hover:text-gray-700"
      @click="emit('close')"
    >
      <i class="fas fa-arrow-left mr-1" aria-hidden="true"></i>All tools
    </button>

    <div class="rounded-lg border border-gray-200 bg-white p-6">
      <h2 class="text-h3 font-semibold text-gray-800">SSH key generator</h2>
      <p class="mt-1 text-body-sm text-gray-500">
        A keypair made here on request and shown once — nothing is saved to your vault. Copy
        both parts now: the private key into the server or tool (Coolify, a VPS) that needs it,
        the public key wherever that side asks for it.
      </p>

      <p v-if="error" role="alert" class="mt-4 rounded-base bg-error-50 px-4 py-3 text-body-sm text-error-600">
        {{ error }}
      </p>

      <!-- Before a key exists: pick the type and go. -->
      <div v-if="!key" class="mt-5 max-w-md space-y-4">
        <div>
          <span class="mb-1.5 block text-body-sm font-medium text-gray-700">Key type</span>
          <div class="flex gap-2">
            <button
              type="button"
              :class="[
                'flex-1 rounded-base border px-3 py-2 text-body-sm font-medium transition',
                type === 'ed25519'
                  ? 'border-primary-500 bg-primary-50 text-primary-700'
                  : 'border-gray-300 text-gray-600 hover:bg-gray-50',
              ]"
              @click="type = 'ed25519'"
            >
              Ed25519
              <span class="block text-caption font-normal text-gray-400">Recommended, smaller</span>
            </button>
            <button
              type="button"
              :class="[
                'flex-1 rounded-base border px-3 py-2 text-body-sm font-medium transition',
                type === 'rsa'
                  ? 'border-primary-500 bg-primary-50 text-primary-700'
                  : 'border-gray-300 text-gray-600 hover:bg-gray-50',
              ]"
              @click="type = 'rsa'"
            >
              RSA 4096
              <span class="block text-caption font-normal text-gray-400">For older systems</span>
            </button>
          </div>
        </div>

        <div>
          <label for="ssh-comment" class="mb-1.5 block text-body-sm font-medium text-gray-700">
            Comment <span class="font-normal text-gray-400">(optional)</span>
          </label>
          <input
            id="ssh-comment"
            v-model="comment"
            type="text"
            placeholder="e.g. deploy@coolify"
            class="w-full rounded-base border border-gray-300 px-3 py-2 text-body-sm outline-none focus:ring-2 focus:ring-primary-500"
          />
          <p class="mt-1 text-caption text-gray-400">
            Shown at the end of the public key, to help tell keys apart later.
          </p>
        </div>

        <button
          type="button"
          :disabled="running"
          class="w-full rounded-base gradient-main py-2 font-semibold text-white disabled:opacity-60"
          @click="generate"
        >
          <span v-if="running"><i class="fas fa-circle-notch fa-spin mr-2" aria-hidden="true"></i>Generating…</span>
          <span v-else>Generate keypair</span>
        </button>
      </div>

      <!-- The result: both halves, ready to copy. -->
      <div v-else class="mt-5 max-w-2xl space-y-4">
        <div>
          <div class="mb-1.5 flex items-center justify-between">
            <span class="text-body-sm font-medium text-gray-700">Private key</span>
            <button
              type="button"
              class="text-body-sm font-medium text-primary-600 transition hover:text-primary-700"
              @click="copy('private', key.private_key)"
            >
              <i :class="['fas mr-1', copied === 'private' ? 'fa-check' : 'fa-copy']" aria-hidden="true"></i>
              {{ copied === "private" ? "Copied" : "Copy" }}
            </button>
          </div>
          <textarea
            readonly
            rows="14"
            class="w-full resize-y rounded-base border border-gray-300 bg-gray-50 px-3 py-2 font-mono text-caption text-gray-800 outline-none focus:ring-2 focus:ring-primary-500"
            :value="key.private_key"
            @focus="$event.target.select()"
          ></textarea>
          <p class="mt-1 text-caption text-error-600">
            This won't be shown again. Paste it where it's needed before you leave this page.
          </p>
        </div>

        <div>
          <div class="mb-1.5 flex items-center justify-between">
            <span class="text-body-sm font-medium text-gray-700">Public key</span>
            <button
              type="button"
              class="text-body-sm font-medium text-primary-600 transition hover:text-primary-700"
              @click="copy('public', key.public_key)"
            >
              <i :class="['fas mr-1', copied === 'public' ? 'fa-check' : 'fa-copy']" aria-hidden="true"></i>
              {{ copied === "public" ? "Copied" : "Copy" }}
            </button>
          </div>
          <textarea
            readonly
            rows="3"
            class="w-full resize-none rounded-base border border-gray-300 bg-gray-50 px-3 py-2 font-mono text-caption text-gray-800 outline-none focus:ring-2 focus:ring-primary-500"
            :value="key.public_key"
            @focus="$event.target.select()"
          ></textarea>
        </div>

        <p v-if="key.fingerprint" class="text-caption text-gray-400">
          Fingerprint: <code class="font-mono">{{ key.fingerprint }}</code>
        </p>

        <button
          type="button"
          class="rounded-base border border-gray-300 bg-white px-4 py-2 text-body-sm font-medium text-gray-700 transition hover:bg-gray-50"
          @click="reset"
        >
          Generate another
        </button>
      </div>
    </div>
  </div>
</template>

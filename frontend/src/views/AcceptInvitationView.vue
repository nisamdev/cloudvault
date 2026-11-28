<script setup>
import { computed, onMounted, ref } from "vue";
import { useRoute, useRouter } from "vue-router";
import api from "@/api/client";
import { useAuthStore } from "@/stores/auth";

const route = useRoute();
const router = useRouter();
const auth = useAuthStore();

const invitation = ref(null);
const loading = ref(true);
const accepting = ref(false);
const error = ref("");

const token = computed(() => route.params.token);

// The invitation is addressed to one mailbox; the API rejects acceptance from
// any other account, so say so before the user tries.
const wrongAccount = computed(
  () => auth.isAuthenticated && invitation.value && auth.user.email !== invitation.value.email,
);

onMounted(async () => {
  try {
    const { data } = await api.get(`/invitations/${token.value}`);
    invitation.value = data.invitation;
  } catch (e) {
    error.value = e.userMessage;
  } finally {
    loading.value = false;
  }
});

async function accept() {
  accepting.value = true;
  error.value = "";

  try {
    await api.post(`/invitations/${token.value}/accept`);
    // Refresh the session so the new family and role are in the store.
    await auth.restoreSession();
    router.push({ name: "dashboard" });
  } catch (e) {
    error.value = e.userMessage;
  } finally {
    accepting.value = false;
  }
}

function signIn() {
  router.push({ name: "login", query: { redirect: route.fullPath } });
}

// --- Creating an account, right here --------------------------------------
//
// This invitation is the only way in: there is no open /register to send
// someone off to, so the account gets made on this same screen, against
// this same token, rather than a second page that would have to re-check
// everything this one already knows.
const showRegisterForm = ref(false);
const fullName = ref("");
const password = ref("");
const passwordConfirmation = ref("");
const acceptedTerms = ref(false);
const registering = ref(false);
const formError = ref("");
const fieldErrors = ref({});

const MIN_PASSWORD_LENGTH = 8;

const passwordStrength = computed(() => {
  const value = password.value;
  if (!value) return { score: 0, label: "", className: "bg-gray-200" };

  let score = 0;
  if (value.length >= MIN_PASSWORD_LENGTH) score += 1;
  if (value.length >= 12) score += 1;
  if (/[A-Z]/.test(value) && /[a-z]/.test(value)) score += 1;
  if (/\d/.test(value)) score += 1;
  if (/[^A-Za-z0-9]/.test(value)) score += 1;

  if (score <= 2) return { score, label: "Weak", className: "bg-error-500" };
  if (score <= 3) return { score, label: "Fair", className: "bg-warning-500" };
  if (score <= 4) return { score, label: "Good", className: "bg-info-500" };
  return { score, label: "Strong", className: "bg-success-500" };
});

const passwordsMatch = computed(
  () => !passwordConfirmation.value || password.value === passwordConfirmation.value,
);

const canSubmitRegister = computed(
  () =>
    password.value.length >= MIN_PASSWORD_LENGTH &&
    passwordsMatch.value &&
    acceptedTerms.value &&
    !registering.value,
);

async function submitRegister() {
  formError.value = "";
  fieldErrors.value = {};

  if (!passwordsMatch.value) {
    fieldErrors.value = { password_confirmation: "Passwords do not match." };
    return;
  }

  registering.value = true;
  try {
    await auth.registerViaInvitation(token.value, {
      password: password.value,
      full_name: fullName.value,
      timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    });
    router.push({ name: "dashboard" });
  } catch (e) {
    formError.value = e.userMessage;
    fieldErrors.value = e.fieldErrors ?? {};
  } finally {
    registering.value = false;
  }
}
</script>

<template>
  <div class="flex min-h-screen items-center justify-center bg-gray-50 p-4">
    <div class="w-full max-w-md rounded-xl bg-white p-8 text-center shadow-lg">
      <div v-if="loading" class="py-8">
        <i class="fas fa-circle-notch fa-spin text-2xl text-gray-400" aria-hidden="true"></i>
        <p class="mt-3 text-body text-gray-500">Checking your invitation…</p>
      </div>

      <template v-else-if="invitation">
        <div class="mb-4 inline-block rounded-lg gradient-main p-3">
          <i class="fas fa-users text-2xl text-white" aria-hidden="true"></i>
        </div>

        <h1 class="text-h2 font-bold text-gray-800">
          Join {{ invitation.family_name }}
        </h1>
        <p class="mt-2 text-body text-gray-600">
          {{ invitation.invited_by }} invited
          <strong>{{ invitation.email }}</strong>
          to join as <strong>{{ invitation.role }}</strong>.
        </p>

        <p
          v-if="error"
          role="alert"
          class="mt-4 rounded-base bg-error-50 px-4 py-3 text-body-sm text-error-600"
        >
          {{ error }}
        </p>

        <p
          v-if="wrongAccount"
          class="mt-4 rounded-base bg-warning-50 px-4 py-3 text-body-sm text-warning-600"
        >
          You're signed in as {{ auth.user.email }}. Sign in as
          {{ invitation.email }} to accept this invitation.
        </p>

        <!-- Already have an account, or are already signed in: accept directly. -->
        <div v-if="!showRegisterForm" class="mt-6 text-left">
          <div class="text-center">
            <button
              v-if="auth.isAuthenticated && !wrongAccount"
              type="button"
              :disabled="accepting"
              class="w-full rounded-base gradient-main py-2 font-semibold text-white transition hover:opacity-95 disabled:opacity-60"
              @click="accept"
            >
              <span v-if="accepting">
                <i class="fas fa-circle-notch fa-spin mr-2" aria-hidden="true"></i>Joining…
              </span>
              <span v-else>Accept invitation</span>
            </button>

            <button
              v-else
              type="button"
              class="w-full rounded-base gradient-main py-2 font-semibold text-white transition hover:opacity-95"
              @click="signIn"
            >
              Sign in to accept
            </button>

            <!-- The invitation is the only door in: creating the account
                 happens right here, against this same token, not on a
                 separate open sign-up page. -->
            <button
              v-if="!auth.isAuthenticated"
              type="button"
              class="mt-3 block w-full text-body-sm font-medium text-primary-600 hover:text-primary-700"
              @click="showRegisterForm = true"
            >
              Don't have an account? Create one
            </button>
          </div>
        </div>

        <!-- Creating the account this invitation is for. -->
        <form v-else class="mt-6 space-y-4 text-left" novalidate @submit.prevent="submitRegister">
          <button
            type="button"
            class="text-body-sm font-medium text-gray-500 transition hover:text-gray-700"
            @click="showRegisterForm = false"
          >
            <i class="fas fa-arrow-left mr-1" aria-hidden="true"></i>Back
          </button>

          <p
            v-if="formError"
            role="alert"
            class="rounded-base bg-error-50 px-4 py-3 text-body-sm text-error-600"
          >
            {{ formError }}
          </p>

          <div>
            <label for="invite-full-name" class="mb-1.5 block text-body-sm font-medium text-gray-700">
              Full name
            </label>
            <input
              id="invite-full-name"
              v-model="fullName"
              type="text"
              autocomplete="name"
              placeholder="Dad Smith"
              class="w-full rounded-base border border-gray-300 px-4 py-2 outline-none focus:border-transparent focus:ring-2 focus:ring-primary-500"
            />
          </div>

          <div>
            <span class="mb-1.5 block text-body-sm font-medium text-gray-700">Email address</span>
            <input
              type="email"
              disabled
              :value="invitation.email"
              class="w-full rounded-base border border-gray-200 bg-gray-50 px-4 py-2 text-gray-500 outline-none"
            />
            <p class="mt-1 text-caption text-gray-400">This invitation is addressed to this email.</p>
          </div>

          <div>
            <label for="invite-password" class="mb-1.5 block text-body-sm font-medium text-gray-700">
              Password
            </label>
            <input
              id="invite-password"
              v-model="password"
              type="password"
              autocomplete="new-password"
              required
              :minlength="MIN_PASSWORD_LENGTH"
              placeholder="At least 8 characters"
              :aria-invalid="Boolean(fieldErrors.password)"
              :aria-describedby="fieldErrors.password ? 'invite-password-error' : 'invite-password-strength'"
              class="w-full rounded-base border border-gray-300 px-4 py-2 outline-none focus:border-transparent focus:ring-2 focus:ring-primary-500"
            />

            <div v-if="password" id="invite-password-strength" class="mt-2">
              <div class="h-1 w-full overflow-hidden rounded-full bg-gray-200">
                <div
                  class="h-full transition-all duration-200"
                  :class="passwordStrength.className"
                  :style="{ width: `${(passwordStrength.score / 5) * 100}%` }"
                ></div>
              </div>
              <p class="mt-1 text-caption text-gray-500" aria-live="polite">
                Password strength: {{ passwordStrength.label }}
              </p>
            </div>

            <p v-if="fieldErrors.password" id="invite-password-error" class="mt-1 text-caption text-error-600">
              {{ fieldErrors.password }}
            </p>
          </div>

          <div>
            <label for="invite-password-confirmation" class="mb-1.5 block text-body-sm font-medium text-gray-700">
              Confirm password
            </label>
            <input
              id="invite-password-confirmation"
              v-model="passwordConfirmation"
              type="password"
              autocomplete="new-password"
              required
              :aria-invalid="!passwordsMatch"
              :aria-describedby="!passwordsMatch ? 'invite-confirmation-error' : undefined"
              class="w-full rounded-base border border-gray-300 px-4 py-2 outline-none focus:border-transparent focus:ring-2 focus:ring-primary-500"
            />
            <p
              v-if="!passwordsMatch"
              id="invite-confirmation-error"
              role="alert"
              class="mt-1 text-caption text-error-600"
            >
              Passwords do not match.
            </p>
          </div>

          <label class="flex items-start gap-2 text-body-sm text-gray-700">
            <input
              v-model="acceptedTerms"
              type="checkbox"
              required
              class="mt-1 rounded border-gray-300 text-primary-600 focus:ring-primary-500"
            />
            <span>I agree to the Terms of Service and Privacy Policy</span>
          </label>

          <button
            type="submit"
            :disabled="!canSubmitRegister"
            class="w-full rounded-base gradient-main py-2 font-semibold text-white transition hover:opacity-95 disabled:cursor-not-allowed disabled:opacity-60"
          >
            <span v-if="registering">
              <i class="fas fa-circle-notch fa-spin mr-2" aria-hidden="true"></i>Creating account…
            </span>
            <span v-else>Create account &amp; join {{ invitation.family_name }}</span>
          </button>
        </form>
      </template>

      <template v-else>
        <i class="fas fa-link-slash text-4xl text-gray-300" aria-hidden="true"></i>
        <h1 class="mt-4 text-h2 font-bold text-gray-800">Invitation not valid</h1>
        <p class="mt-2 text-body text-gray-600">
          {{ error || "This invitation has expired or has already been used." }}
        </p>
        <RouterLink
          :to="{ name: 'login' }"
          class="mt-6 inline-block rounded-base gradient-main px-6 py-2 font-semibold text-white"
        >
          Go to sign in
        </RouterLink>
      </template>
    </div>
  </div>
</template>

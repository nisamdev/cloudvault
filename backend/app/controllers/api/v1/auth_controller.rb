# frozen_string_literal: true

module Api
  module V1
    # Session lifecycle: login, refresh, logout.
    #
    # Token model (from PHASE1_IMPLEMENTATION_GUIDE.md, hardened):
    #   access token  — JWT, ~15 min, returned in the body, held in memory by the SPA
    #   refresh token — opaque, 7 days, httpOnly cookie, rotated on every use
    #
    # The guide's example stores the access token in localStorage. We don't: any
    # XSS would be able to read it. Keeping it in memory and putting the refresh
    # token in an httpOnly cookie means script on the page can steal neither.
    #
    # There is no open registration here on purpose: the only way an account
    # comes into existence is InvitationsController#register, from a family
    # invitation someone already in a family sent. A vault with nothing in it
    # is not worth signing up for by yourself, and an account with nowhere to
    # put things is the stray state that kept showing up when sign-up stood on
    # its own.
    class AuthController < BaseController
      include SessionIssuable

      # Logout is deliberately unauthenticated: a user whose access token has
      # already expired must still be able to end the session and clear the
      # cookie. It only ever revokes the refresh token the caller presents.
      allow_unauthenticated :login, :refresh, :logout

      # POST /api/v1/auth/login
      def login
        user = User.find_by(email: params[:email].to_s.strip.downcase)

        # authenticate returns false for a nil digest (OAuth-only accounts), so
        # both "no such user" and "wrong password" land here with one message —
        # revealing which it was would enumerate accounts.
        unless user&.authenticate(params[:password].to_s)
          return render_error(
            message: "That email or password is incorrect.",
            code: "invalid_credentials",
            status: :unauthorized
          )
        end

        user.update_column(:last_signed_in_at, Time.current)
        issue_session(user, status: :ok)
      end

      # POST /api/v1/auth/refresh
      def refresh
        token = cookies.encrypted[REFRESH_COOKIE] || params[:refresh_token]
        record = RefreshToken.find_by_raw_token(token)

        if record.nil?
          return render_error(
            message: "Your session has expired. Please sign in again.",
            code: "invalid_refresh_token",
            status: :unauthorized
          )
        end

        # A token that was already rotated is being replayed — assume theft and
        # end every session this user has.
        if record.detect_replay!
          Rails.logger.warn("[auth] refresh token replay for user #{record.user_id}")
          clear_refresh_cookie
          return render_error(
            message: "Your session was ended for security reasons. Please sign in again.",
            code: "refresh_token_replayed",
            status: :unauthorized
          )
        end

        unless record.active?
          clear_refresh_cookie
          return render_error(
            message: "Your session has expired. Please sign in again.",
            code: "expired_refresh_token",
            status: :unauthorized
          )
        end

        issue_session(record.user, rotating: record, status: :ok)
      end

      # POST /api/v1/auth/logout
      def logout
        token = cookies.encrypted[REFRESH_COOKIE]
        RefreshToken.find_by_raw_token(token)&.revoke!
        clear_refresh_cookie

        head :no_content
      end

      # GET /api/v1/auth/me
      def me
        render json: session_payload(current_user, access_token: nil).except(:access_token)
      end
    end
  end
end

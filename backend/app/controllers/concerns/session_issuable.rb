# frozen_string_literal: true

# Turns a User into an active session: an access token in the body and a
# refresh token in an httpOnly cookie.
#
# Shared by AuthController (login, refresh) and InvitationsController
# (registering through an invite is the only other way an account is ever
# handed a session) so the two can never drift on cookie flags or payload
# shape.
module SessionIssuable
  extend ActiveSupport::Concern

  REFRESH_COOKIE = :cloudvault_refresh_token

  private

  def issue_session(user, status:, rotating: nil)
    new_refresh = nil

    ActiveRecord::Base.transaction do
      new_refresh = user.refresh_tokens.create!(
        user_agent: request.user_agent&.truncate(255),
        ip_address: request.remote_ip
      )

      # Point the old token at its successor so a later replay is detectable.
      rotating&.update!(replaced_by: new_refresh, revoked_at: Time.current, last_used_at: Time.current)
    end

    set_refresh_cookie(new_refresh)

    access_token = JwtService.encode({ sub: user.id, email: user.email })
    render json: session_payload(user, access_token: access_token), status: status
  end

  def session_payload(user, access_token:)
    membership = user.primary_membership

    {
      access_token: access_token,
      expires_in: JwtService.access_ttl.to_i,
      user: {
        id: user.id,
        email: user.email,
        full_name: user.full_name,
        avatar_url: user.avatar_url,
        timezone: user.timezone,
        storage_quota: user.storage_quota,
        storage_used: user.storage_used,
        storage_percent_used: user.storage_percent_used
      },
      family: membership && {
        id: membership.family_id,
        name: membership.family.name,
        role: membership.role,
        # Being in a family whose things are shut to you is a real state,
        # and one the screen has to be able to explain. Without this it
        # simply shows nothing and says nothing about why.
        can_use_vault: membership.can_use_vault?,
        storage_quota: membership.family.family_storage_quota,
        storage_used: membership.family.family_storage_used
      },
      # All of them, so the app can offer a switcher. An account may belong
      # to several families, or to none — neither is a broken state.
      families: user.family_memberships.includes(:family).map do |m|
        { id: m.family_id, name: m.family.name, role: m.role, can_use_vault: m.can_use_vault? }
      end
    }
  end

  def set_refresh_cookie(refresh_token)
    cookies.encrypted[REFRESH_COOKIE] = {
      value: refresh_token.raw_token,
      httponly: true,
      secure: cookie_secure?,
      # The SPA and API are same-origin in dev (via the Vite proxy) but may
      # be different subdomains in production, which needs SameSite=None.
      same_site: cookie_same_site,
      expires: refresh_token.expires_at,
      path: "/"
    }
  end

  def clear_refresh_cookie
    cookies.delete(REFRESH_COOKIE, path: "/", same_site: cookie_same_site, secure: cookie_secure?)
  end

  def cookie_secure?
    ENV.fetch("COOKIE_SECURE", Rails.env.production?.to_s) == "true"
  end

  def cookie_same_site
    ENV.fetch("COOKIE_SAME_SITE", Rails.env.production? ? "none" : "lax").to_sym
  end
end

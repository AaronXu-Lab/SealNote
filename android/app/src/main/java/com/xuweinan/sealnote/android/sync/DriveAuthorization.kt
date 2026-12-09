package com.xuweinan.sealnote.android.sync

import android.accounts.Account
import android.content.Context
import android.content.Intent
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.Scope
import kotlinx.coroutines.tasks.await

internal class DriveAuthorization(context: Context) {
    private val client = Identity.getAuthorizationClient(context)

    suspend fun authorize(account: DriveAccount?): AuthorizationResult {
        val request = AuthorizationRequest.builder().setRequestedScopes(listOf(scope))
        if (account != null) request.setAccount(Account(account.email, "com.google"))
        return client.authorize(request.build()).await()
    }

    fun result(intent: Intent?): AuthorizationResult = client.getAuthorizationResultFromIntent(intent)

    fun token(result: AuthorizationResult): String {
        if (scope.scopeUri !in result.grantedScopes) throw AuthorizationRequiredException()
        return result.accessToken?.takeIf(String::isNotBlank) ?: throw AuthorizationRequiredException()
    }

    suspend fun clearToken(token: String) = client.clearToken(ClearTokenRequest.builder().setToken(token).build()).await()

    private companion object {
        val scope = Scope("https://www.googleapis.com/auth/drive.appdata")
    }
}

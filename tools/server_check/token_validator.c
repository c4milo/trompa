/*
 * A validator of tokens for the checks against real servers: PostgreSQL 18 and later ask a module whether a token is
 * good (oauth-validators.sgml). This one takes each token that starts with "good", for each user.
 *
 * tools/check_servers.py builds it for the server that it checks. It is never linked with trompa.
 */
#include "postgres.h"

#include "fmgr.h"
#include "libpq/oauth.h"

PG_MODULE_MAGIC;

static const char good_start[] = "good";

static bool validate(const ValidatorModuleState *state, const char *token, const char *role, ValidatorModuleResult *result)
{
    (void) state;
    (void) role;
    result->authorized = strncmp(token, good_start, sizeof(good_start) - 1) == 0;
    return true;
}

static const OAuthValidatorCallbacks callbacks = {
    .magic = PG_OAUTH_VALIDATOR_MAGIC,
    .validate_cb = validate,
};

const OAuthValidatorCallbacks *_PG_oauth_validator_module_init(void)
{
    return &callbacks;
}

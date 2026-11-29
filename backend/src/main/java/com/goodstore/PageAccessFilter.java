package com.goodstore;

import java.io.IOException;
import java.util.Locale;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.servlet.http.HttpSession;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;

// Only signed-in people can open the app view, and signed-in people skip the landing page.
@Component
public class PageAccessFilter extends OncePerRequestFilter {
    private static final String APP = "/user/app/index.html";
    private static final String OWNER_APP = APP + "?role=owner";
    private static final String CUSTOMER_LOGIN = "/user/login.html?from=app";
    private static final String OWNER_LOGIN = "/Shop%20owner%20log%20in%20screen/shop-owner-login.html?from=app";
    private final RememberMeService rememberMe;

    public PageAccessFilter(RememberMeService rememberMe) { this.rememberMe = rememberMe; }

    // Decoded path without ";params", in lower case, without a trailing slash, so "/USER/app/index.html;x" cannot skip the check.
    private static String path(HttpServletRequest request) {
        String path = (request.getServletPath() + (request.getPathInfo() == null ? "" : request.getPathInfo())).toLowerCase(Locale.ROOT);
        while (path.length() > 1 && path.endsWith("/")) path = path.substring(0, path.length() - 1);
        return path.isEmpty() ? "/" : path;
    }
    private static boolean isLanding(String path) { return path.equals("/") || path.equals("/user/index.html"); }
    private static boolean isApp(String path) { return path.equals("/user/app") || path.equals(APP); }

    @Override
    protected boolean shouldNotFilter(HttpServletRequest request) {
        String path = path(request);
        return !isLanding(path) && !isApp(path);
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain) throws ServletException, IOException {
        try {
            rememberMe.restore(request, "OWNER");
            rememberMe.restore(request, "CUSTOMER");
        } catch (RuntimeException databaseDown) { /* Treat as signed out; the page then shows its own "could not load" message. */ }
        HttpSession session = request.getSession(false);
        boolean customer = session != null && session.getAttribute("customerId") instanceof Long;
        boolean owner = session != null && session.getAttribute("shopId") instanceof Long;
        String path = path(request);
        String target;
        if (isLanding(path)) {
            target = customer ? APP : owner ? OWNER_APP : null;
        } else if ("owner".equals(request.getParameter("role"))) {
            target = !owner ? OWNER_LOGIN : path.equals(APP) ? null : OWNER_APP;
        } else if (customer) {
            target = path.equals(APP) ? null : APP;
        } else {
            target = owner ? OWNER_APP : CUSTOMER_LOGIN;
        }
        if (target == null) { chain.doFilter(request, response); return; }
        response.setHeader("Cache-Control", "no-store");
        response.sendRedirect(target);
    }
}

package com.backend.boundedContext.coupon.in;

import com.backend.boundedContext.coupon.app.CouponFacade;
import com.backend.boundedContext.coupon.app.dto.SellerCouponMonthlyStatsDto;
import com.backend.global.security.JwtAccessDeniedHandler;
import com.backend.global.security.JwtAuthenticationEntryPoint;
import com.backend.global.security.JwtTokenProvider;
import com.backend.global.security.SecurityConfig;
import com.backend.global.security.SecurityErrorResponseWriter;
import com.backend.shared.member.dto.MemberRole;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.webmvc.test.autoconfigure.WebMvcTest;
import org.springframework.context.annotation.Import;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.ResultActions;
import org.springframework.test.web.servlet.request.MockHttpServletRequestBuilder;

import java.time.YearMonth;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.BDDMockito.given;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/**
 * 판매자 쿠폰 한 달 사용 집계: month의 연도 범위(2000~2100) 검사
 */
@WebMvcTest(ApiV1SellerCouponController.class)
@Import({SecurityConfig.class, JwtTokenProvider.class, JwtAuthenticationEntryPoint.class,
        JwtAccessDeniedHandler.class, SecurityErrorResponseWriter.class})
class ApiV1SellerCouponControllerStatsTest {

    @Autowired
    private MockMvc mockMvc;

    @Autowired
    private JwtTokenProvider jwtTokenProvider;

    @MockitoBean
    private CouponFacade couponFacade;

    @Test
    @DisplayName("연도가 범위 안이면 그 달로 집계한다")
    void validMonth() throws Exception {
        given(couponFacade.getSellerCouponMonthlyStats(anyLong(), eq(YearMonth.of(2026, 11))))
                .willReturn(new SellerCouponMonthlyStatsDto("2026-11", 36, 170_600));

        perform(get("/api/v1/seller/coupons/stats").param("month", "2026-11"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.usedCount").value(36));
    }

    @Test
    @DisplayName("형식은 맞지만 연도가 극단적인 값이면 집계 전에 400으로 막는다")
    void extremeYear() throws Exception {
        perform(get("/api/v1/seller/coupons/stats").param("month", "+999999999-12"))
                .andExpect(status().isBadRequest());

        verify(couponFacade, never()).getSellerCouponMonthlyStats(anyLong(), any());
    }

    @Test
    @DisplayName("연도가 2000 미만이거나 2100 초과면 400")
    void outOfRangeYear() throws Exception {
        perform(get("/api/v1/seller/coupons/stats").param("month", "1999-12"))
                .andExpect(status().isBadRequest());
        perform(get("/api/v1/seller/coupons/stats").param("month", "2101-01"))
                .andExpect(status().isBadRequest());

        verify(couponFacade, never()).getSellerCouponMonthlyStats(anyLong(), any());
    }

    private ResultActions perform(MockHttpServletRequestBuilder request) throws Exception {
        String token = jwtTokenProvider.createAccessToken(1L, MemberRole.USER);
        return mockMvc.perform(request.header("Authorization", "Bearer " + token));
    }
}

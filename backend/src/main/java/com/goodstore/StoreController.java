package com.goodstore;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.servlet.http.HttpSession;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.support.GeneratedKeyHolder;
import org.springframework.jdbc.support.KeyHolder;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

@RestController
@RequestMapping("/api")
public class StoreController {
    private final JdbcTemplate db;
    private final RememberMeService rememberMe;
    private final SecureRandom random = new SecureRandom();
    private final ZoneId zone;
    public StoreController(JdbcTemplate db, RememberMeService rememberMe, @Value("${app.time-zone}") String timeZone) { this.db = db; this.rememberMe = rememberMe; this.zone = ZoneId.of(timeZone); }
    // The shop's local time now. Deadlines are saved as local times, so compare with this, not MySQL NOW().
    private LocalDateTime now() { return LocalDateTime.now(zone); }

    private ResponseStatusException bad(String message) { return new ResponseStatusException(HttpStatus.BAD_REQUEST, message); }
    private String required(Map<String, Object> data, String key, int max) {
        String value = String.valueOf(data.getOrDefault(key, "")).trim();
        if (value.isEmpty() || value.length() > max || value.equals("null")) throw bad("Invalid " + key);
        return value;
    }
    private int positive(Map<String, Object> data, String key) {
        try { int value = Integer.parseInt(required(data, key, 10)); if (value <= 0) throw bad("Invalid " + key); return value; }
        catch (NumberFormatException e) { throw bad("Invalid " + key); }
    }
    private String hash(String password, byte[] salt) {
        try { PBEKeySpec spec = new PBEKeySpec(password.toCharArray(), salt, 210000, 256); return Base64.getEncoder().encodeToString(SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded()); }
        catch (Exception e) { throw new IllegalStateException(e); }
    }
    private String newHash(String password) { byte[] salt = new byte[16]; random.nextBytes(salt); return Base64.getEncoder().encodeToString(salt) + ":" + hash(password, salt); }
    // True when the email has an account of the other type and the password is right for it.
    private boolean otherAccountMatches(String sql, String email, String password) { return db.queryForList(sql, String.class, email).stream().anyMatch(stored -> verify(password, stored)); }
    private boolean verify(String password, String stored) {
        try { String[] parts = stored.split(":"); return MessageDigest.isEqual(hash(password, Base64.getDecoder().decode(parts[0])).getBytes(StandardCharsets.UTF_8), parts[1].getBytes(StandardCharsets.UTF_8)); }
        catch (Exception e) { return false; }
    }
    private long insert(String sql, Object... values) {
        KeyHolder key = new GeneratedKeyHolder();
        db.update(connection -> { var statement = connection.prepareStatement(sql, new String[]{"id"}); for (int i = 0; i < values.length; i++) statement.setObject(i + 1, values[i]); return statement; }, key);
        return key.getKey().longValue();
    }
    private long shop(HttpSession session) {
        Object id = session.getAttribute("shopId");
        if (!(id instanceof Long)) throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Please sign in");
        return (Long) id;
    }
    @PostMapping("/register") @Transactional
    public Map<String, Object> register(@RequestBody Map<String, Object> input, HttpServletRequest request, HttpServletResponse response) {
        String name = required(input, "shopName", 150), email = required(input, "email", 254).toLowerCase(), password = required(input, "password", 128);
        if (!email.matches("^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$") || password.length() < 10) throw bad("Enter a valid email and a password of at least 10 characters");
        if (!db.queryForList("SELECT id FROM gs_owners WHERE email = ?", email).isEmpty()) throw new ResponseStatusException(HttpStatus.CONFLICT, "Email already registered");
        if (!db.queryForList("SELECT id FROM gs_customers WHERE email = ?", email).isEmpty()) throw new ResponseStatusException(HttpStatus.CONFLICT, "Email already registered");
        long id = insert("INSERT INTO gs_shops(name) VALUES (?)", name);
        insert("INSERT INTO gs_owners(shop_id,email,password_hash) VALUES (?,?,?)", id, email, newHash(password));
        HttpSession session = request.getSession(true); request.changeSessionId(); session.setAttribute("shopId", id);
        rememberMe.setRemembered(request, response, "OWNER", id, Boolean.TRUE.equals(input.get("rememberMe")));
        return Map.of("shopName", name);
    }
    @PostMapping("/login")
    public Map<String, Object> login(@RequestBody Map<String, Object> input, HttpServletRequest request, HttpServletResponse response) {
        String email = required(input, "email", 254).toLowerCase(), password = required(input, "password", 128);
        List<Map<String, Object>> rows = db.queryForList("SELECT o.shop_id, o.password_hash, s.name FROM gs_owners o JOIN gs_shops s ON s.id=o.shop_id WHERE o.email=?", email);
        if (rows.isEmpty() || !verify(password, (String) rows.get(0).get("password_hash"))) {
            if (otherAccountMatches("SELECT password_hash FROM gs_customers WHERE email=?", email, password)) throw new ResponseStatusException(HttpStatus.CONFLICT, "This is a customer account");
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Incorrect email or password");
        }
        HttpSession session = request.getSession(true); request.changeSessionId(); session.setAttribute("shopId", ((Number) rows.get(0).get("shop_id")).longValue());
        rememberMe.setRemembered(request, response, "OWNER", ((Number) rows.get(0).get("shop_id")).longValue(), Boolean.TRUE.equals(input.get("rememberMe")));
        return Map.of("shopName", rows.get(0).get("name"));
    }
    @PostMapping("/logout") public Map<String, Boolean> logout(HttpServletRequest request, HttpServletResponse response) { rememberMe.logout(request,response,"OWNER"); HttpSession session=request.getSession(false); if(session!=null) { session.removeAttribute("shopId"); request.changeSessionId(); } return Map.of("ok", true); }
    private void attachGuestBookings(HttpSession session, long customerId) {
        String token = (String) session.getAttribute("customerToken");
        if (token != null) {
            db.update("INSERT INTO gs_customer_bookings(booking_id,customer_id) SELECT b.id, ? FROM gs_bookings b LEFT JOIN gs_customer_bookings cb ON cb.booking_id=b.id WHERE b.customer_token=? AND cb.booking_id IS NULL", customerId, token);
            session.removeAttribute("customerToken");
        }
    }
    @PostMapping("/customer/register") @Transactional
    public Map<String, Object> customerRegister(@RequestBody Map<String, Object> input, HttpServletRequest request, HttpServletResponse response) {
        String name = required(input, "name", 150), email = required(input, "email", 254).toLowerCase(java.util.Locale.ROOT), password = required(input, "password", 128);
        if (!email.matches("^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$") || password.length() < 10) throw bad("Enter a valid email and a password of at least 10 characters");
        if (!db.queryForList("SELECT id FROM gs_customers WHERE email=?", email).isEmpty()) throw new ResponseStatusException(HttpStatus.CONFLICT, "Email already registered");
        if (!db.queryForList("SELECT id FROM gs_owners WHERE email=?", email).isEmpty()) throw new ResponseStatusException(HttpStatus.CONFLICT, "Email already registered");
        long id = insert("INSERT INTO gs_customers(name,email,password_hash) VALUES (?,?,?)", name, email, newHash(password));
        HttpSession session = request.getSession(true);
        request.changeSessionId();
        attachGuestBookings(session, id);
        session.setAttribute("customerId", id);
        rememberMe.setRemembered(request, response, "CUSTOMER", id, Boolean.TRUE.equals(input.get("rememberMe")));
        return Map.of("name", name, "email", email);
    }
    @PostMapping("/customer/login") @Transactional
    public Map<String, Object> customerLogin(@RequestBody Map<String, Object> input, HttpServletRequest request, HttpServletResponse response) {
        String email = required(input, "email", 254).toLowerCase(java.util.Locale.ROOT), password = required(input, "password", 128);
        List<Map<String, Object>> rows = db.queryForList("SELECT c.id,c.name,c.password_hash FROM gs_customers c WHERE c.email=? AND NOT EXISTS (SELECT 1 FROM gs_owners o WHERE o.email=c.email)", email);
        if (rows.isEmpty() || !verify(password, (String) rows.get(0).get("password_hash"))) {
            if (otherAccountMatches("SELECT password_hash FROM gs_owners WHERE email=?", email, password)) throw new ResponseStatusException(HttpStatus.CONFLICT, "This is a shop owner account");
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Incorrect email or password");
        }
        long id = ((Number) rows.get(0).get("id")).longValue();
        HttpSession session = request.getSession(true);
        request.changeSessionId();
        attachGuestBookings(session, id);
        session.setAttribute("customerId", id);
        rememberMe.setRemembered(request, response, "CUSTOMER", id, Boolean.TRUE.equals(input.get("rememberMe")));
        return Map.of("name", rows.get(0).get("name"), "email", email);
    }
    @GetMapping("/customer/me")
    public Map<String, Object> customerMe(HttpSession session) {
        Object id = session.getAttribute("customerId");
        if (!(id instanceof Long)) throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Please sign in");
        List<Map<String, Object>> rows = db.queryForList("SELECT name,email FROM gs_customers WHERE id=?", id);
        if (rows.isEmpty()) throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Please sign in");
        return rows.get(0);
    }
    @PostMapping("/customer/logout") public Map<String, Boolean> customerLogout(HttpServletRequest request, HttpServletResponse response) { rememberMe.logout(request,response,"CUSTOMER"); HttpSession session=request.getSession(false); if(session!=null) { session.removeAttribute("customerId"); session.removeAttribute("customerToken"); request.changeSessionId(); } return Map.of("ok", true); }
    @GetMapping("/owner/me") public Map<String, Object> me(HttpSession session) { return Map.of("shopName", db.queryForObject("SELECT name FROM gs_shops WHERE id=?", String.class, shop(session))); }
    @GetMapping("/items") public List<Map<String, Object>> items() { return db.queryForList("SELECT i.id, i.name, s.name AS shopName, i.quantity, i.original_price AS originalPrice, i.sale_price AS salePrice, i.deadline, i.sold_out AS soldOut, CONCAT('/api/items/',i.id,'/image') AS photo FROM gs_items i JOIN gs_shops s ON s.id=i.shop_id WHERE i.deleted=FALSE AND i.deadline>? ORDER BY i.id DESC", now()); }
    @GetMapping("/owner/items") public List<Map<String, Object>> ownerItems(HttpSession session) { return db.queryForList("SELECT id, name, quantity, original_price AS originalPrice, sale_price AS salePrice, deadline, sold_out AS soldOut, CONCAT('/api/items/',id,'/image') AS photo FROM gs_items WHERE shop_id=? AND deleted=FALSE ORDER BY id DESC", shop(session)); }
    @GetMapping(value="/items/{id}/image", produces="image/jpeg") public byte[] image(@PathVariable long id) { List<byte[]> rows = db.query("SELECT image FROM gs_items WHERE id=? AND deleted=FALSE", (rs, n) -> rs.getBytes(1), id); if (rows.isEmpty() || rows.get(0)==null) throw new ResponseStatusException(HttpStatus.NOT_FOUND); return rows.get(0); }
    private byte[] photo(Map<String, Object> input) {
        String value = required(input, "photo", 4500000);
        if (!value.startsWith("data:image/jpeg;base64,")) throw bad("Please upload a JPEG image");
        try { byte[] bytes = Base64.getDecoder().decode(value.substring(value.indexOf(',')+1)); if (bytes.length < 3 || bytes.length > 3000000 || bytes[0] != (byte)0xff || bytes[1] != (byte)0xd8) throw bad("Invalid photo"); return bytes; }
        catch (IllegalArgumentException e) { throw bad("Invalid photo"); }
    }
    private LocalDateTime deadline(Map<String, Object> input) { try { LocalDateTime value=LocalDateTime.parse(required(input,"deadline",30)); if (!value.isAfter(now())) throw bad("Deadline must be in the future"); return value; } catch (java.time.format.DateTimeParseException e) { throw bad("Invalid deadline"); } }
    @PostMapping("/owner/items") public Map<String, Object> add(@RequestBody Map<String, Object> input, HttpSession session) {
        long shopId=shop(session); String name=required(input,"name",150); int quantity=positive(input,"quantity"), original=positive(input,"originalPrice"), sale=positive(input,"salePrice"); if(sale>original) throw bad("Sale price exceeds original price");
        long id=insert("INSERT INTO gs_items(shop_id,name,quantity,original_price,sale_price,deadline,image) VALUES (?,?,?,?,?,?,?)",shopId,name,quantity,original,sale,deadline(input),photo(input)); return Map.of("id",id);
    }
    @PutMapping("/owner/items/{id}") public Map<String, Boolean> update(@PathVariable long id, @RequestBody Map<String,Object> input, HttpSession session) {
        long sid=shop(session); String name=required(input,"name",150); int quantity; try { quantity=Integer.parseInt(required(input,"quantity",10)); } catch (NumberFormatException e) { throw bad("Invalid quantity"); } if(quantity<0) throw bad("Invalid quantity"); int original=positive(input,"originalPrice"), sale=positive(input,"salePrice"); if(sale>original) throw bad("Sale price exceeds original price"); LocalDateTime until=deadline(input);
        int count = db.update("UPDATE gs_items SET name=?,quantity=?,original_price=?,sale_price=?,deadline=?,sold_out=? WHERE id=? AND shop_id=? AND deleted=FALSE",name,quantity,original,sale,until,Boolean.TRUE.equals(input.get("soldOut")),id,sid);
        if(count==0) throw new ResponseStatusException(HttpStatus.NOT_FOUND); if(input.containsKey("photo")) db.update("UPDATE gs_items SET image=? WHERE id=? AND shop_id=?",photo(input),id,sid); return Map.of("ok",true);
    }
    @DeleteMapping("/owner/items/{id}") public Map<String, Boolean> delete(@PathVariable long id,HttpSession session) { if(db.update("UPDATE gs_items SET deleted=TRUE WHERE id=? AND shop_id=?",id,shop(session))==0) throw new ResponseStatusException(HttpStatus.NOT_FOUND); return Map.of("ok",true); }
    @PostMapping("/bookings") @Transactional public Map<String, Object> book(@RequestBody Map<String,Object> input,HttpSession session) {
        // Only signed-in customers can reserve. Name and email come from the account, so the page asks for nothing.
        Object customerId=session.getAttribute("customerId");
        if(!(customerId instanceof Long)) throw new ResponseStatusException(HttpStatus.UNAUTHORIZED,"Please sign in to reserve");
        var account=db.queryForList("SELECT name,email FROM gs_customers WHERE id=?",customerId);
        if(account.isEmpty()) throw new ResponseStatusException(HttpStatus.UNAUTHORIZED,"Please sign in to reserve");
        long id=positive(input,"itemId"); int qty=positive(input,"quantity"); String name=(String)account.get(0).get("name"), email=(String)account.get(0).get("email"), phone="";
        var rows=db.queryForList("SELECT sale_price FROM gs_items WHERE id=? AND deleted=FALSE AND sold_out=FALSE AND deadline>? AND quantity>=? FOR UPDATE",id,now(),qty); if(rows.isEmpty()) throw new ResponseStatusException(HttpStatus.CONFLICT,"Item unavailable or insufficient quantity");
        String token=(String)session.getAttribute("customerToken"); if(token==null) { byte[] bytes=new byte[32]; random.nextBytes(bytes); token=Base64.getUrlEncoder().withoutPadding().encodeToString(bytes); session.setAttribute("customerToken",token); }
        int price=((Number)rows.get(0).get("sale_price")).intValue(); db.update("UPDATE gs_items SET quantity=quantity-? WHERE id=?",qty,id); long bookingId=insert("INSERT INTO gs_bookings(item_id,customer_token,customer_name,customer_email,customer_phone,quantity,unit_price) VALUES (?,?,?,?,?,?,?)",id,token,name,email,phone,qty,price); db.update("INSERT INTO gs_customer_bookings(booking_id,customer_id) VALUES (?,?)",bookingId,customerId); db.update("INSERT INTO gs_owner_booking_notifications(booking_id) VALUES (?)",bookingId); return Map.of("id",bookingId,"totalPrice",price*qty,"status","REQUESTED");
    }
    @GetMapping("/owner/bookings") public List<Map<String,Object>> ownerBookings(HttpSession session) { return db.queryForList("SELECT b.id,b.customer_name AS customerName,i.name AS productName,b.quantity,b.quantity*b.unit_price AS totalPrice,b.status,b.created_at AS reservedAt FROM gs_bookings b JOIN gs_items i ON b.item_id=i.id WHERE i.shop_id=? ORDER BY b.id DESC",shop(session)); }
    @GetMapping("/owner/bookings/notifications")
    public List<Map<String,Object>> ownerNotifications(HttpSession session) {
        return db.queryForList("SELECT n.id,n.booking_id AS bookingId FROM gs_owner_booking_notifications n JOIN gs_bookings b ON n.booking_id=b.id JOIN gs_items i ON b.item_id=i.id WHERE i.shop_id=? AND n.read_at IS NULL ORDER BY n.id",shop(session));
    }
    @PostMapping("/owner/bookings/notifications/read") @Transactional
    public Map<String,Boolean> markOwnerNotificationsRead(@RequestBody Map<String,Object> input,HttpSession session) {
        long shopId=shop(session);
        Object raw=input.get("ids");
        if(!(raw instanceof List<?> ids) || ids.size()>10000) throw bad("Invalid notification list");
        for(Object value: ids) {
            if(!(value instanceof Number number) || number.longValue()<=0 || number.doubleValue()!=number.longValue()) throw bad("Invalid notification ID");
            db.update("UPDATE gs_owner_booking_notifications n JOIN gs_bookings b ON b.id=n.booking_id JOIN gs_items i ON i.id=b.item_id SET n.read_at=CURRENT_TIMESTAMP WHERE n.id=? AND i.shop_id=? AND n.read_at IS NULL",number.longValue(),shopId);
        }
        return Map.of("ok",true);
    }
    @PostMapping("/owner/bookings/{id}/pickup") @Transactional
    public Map<String, Boolean> pickup(@PathVariable long id,HttpSession session) {
        List<String> statuses = db.query("SELECT b.status FROM gs_bookings b JOIN gs_items i ON b.item_id=i.id WHERE b.id=? AND i.shop_id=? FOR UPDATE", (rs, n) -> rs.getString(1), id, shop(session));
        if(statuses.isEmpty()) throw new ResponseStatusException(HttpStatus.NOT_FOUND);
        if(!"PICKED_UP".equals(statuses.get(0))) {
            db.update("UPDATE gs_bookings SET status='PICKED_UP' WHERE id=?", id);
            db.update("INSERT INTO gs_booking_notifications(booking_id,status) VALUES (?,?)", id, "PICKED_UP");
        }
        return Map.of("ok",true);
    }
    @GetMapping("/my-bookings/notifications")
    public List<Map<String,Object>> unreadNotifications(HttpSession session) {
        String query="SELECT n.id,n.booking_id AS bookingId FROM gs_booking_notifications n JOIN gs_bookings b ON n.booking_id=b.id ";
        Object customerId=session.getAttribute("customerId");
        if(customerId instanceof Long) return db.queryForList(query+"JOIN gs_customer_bookings cb ON cb.booking_id=b.id WHERE cb.customer_id=? AND n.read_at IS NULL ORDER BY n.id",customerId);
        String token=(String)session.getAttribute("customerToken");
        if(token==null) return List.of();
        return db.queryForList(query+"LEFT JOIN gs_customer_bookings cb ON cb.booking_id=b.id WHERE b.customer_token=? AND cb.booking_id IS NULL AND n.read_at IS NULL ORDER BY n.id",token);
    }
    @PostMapping("/my-bookings/notifications/read") @Transactional
    public Map<String,Boolean> markNotificationsRead(@RequestBody Map<String,Object> input,HttpSession session) {
        Object raw=input.get("ids");
        if(!(raw instanceof List<?> ids) || ids.size()>10000) throw bad("Invalid notification list");
        Object customerId=session.getAttribute("customerId");
        String token=(String)session.getAttribute("customerToken");
        if(!(customerId instanceof Long) && token==null) return Map.of("ok",true);
        for(Object value: ids) {
            if(!(value instanceof Number number) || number.longValue()<=0 || number.doubleValue()!=number.longValue()) throw bad("Invalid notification ID");
            if(customerId instanceof Long) db.update("UPDATE gs_booking_notifications n JOIN gs_customer_bookings cb ON cb.booking_id=n.booking_id SET n.read_at=CURRENT_TIMESTAMP WHERE n.id=? AND cb.customer_id=? AND n.read_at IS NULL",number.longValue(),customerId);
            else db.update("UPDATE gs_booking_notifications n JOIN gs_bookings b ON b.id=n.booking_id LEFT JOIN gs_customer_bookings cb ON cb.booking_id=b.id SET n.read_at=CURRENT_TIMESTAMP WHERE n.id=? AND b.customer_token=? AND cb.booking_id IS NULL AND n.read_at IS NULL",number.longValue(),token);
        }
        return Map.of("ok",true);
    }
    @GetMapping("/my-bookings") public List<Map<String,Object>> myBookings(HttpSession session) {
        // Keep all statuses in history, even when an item has been removed from listings.
        String details="SELECT b.id,i.name AS foodName,s.name AS shopName,b.quantity,b.unit_price AS salePrice,b.quantity*b.unit_price AS totalPrice,b.status,b.created_at AS bookedAt FROM gs_bookings b JOIN gs_items i ON b.item_id=i.id JOIN gs_shops s ON i.shop_id=s.id ";
        Object customerId=session.getAttribute("customerId");
        if(customerId instanceof Long) return db.queryForList(details+"JOIN gs_customer_bookings cb ON cb.booking_id=b.id WHERE cb.customer_id=? ORDER BY b.id DESC",customerId);
        String token=(String)session.getAttribute("customerToken");
        if(token==null) return List.of();
        return db.queryForList(details+"LEFT JOIN gs_customer_bookings cb ON cb.booking_id=b.id WHERE b.customer_token=? AND cb.booking_id IS NULL ORDER BY b.id DESC",token);
    }
}
